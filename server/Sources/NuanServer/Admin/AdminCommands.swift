import Fluent
import Foundation
import TranslateCore
import Vapor

// Admin commands on the same executable: `swift run nuan-server <command>`. They print only ids,
// plans, voice ids/labels the owner chose, counts and costs.

private func usd(_ v: Double) -> String { String(format: "$%.4f", v) }

private func shortDate(_ d: Date?) -> String {
    guard let d else { return "-" }
    return d.formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().time(includingFractionalSeconds: false))
}

private func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }

private func device(_ text: String, _ app: Application) async throws -> DeviceRecord {
    guard let id = UUID(uuidString: text), let d = try await DeviceRecord.find(id, on: app.db) else {
        throw CommandError("No device with id \(text). List them with `devices`.")
    }
    return d
}

struct CommandError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

struct DevicesCommand: AsyncCommand {
    struct Signature: CommandSignature {}
    var help: String { "Lists registered devices with their plan, extra voices and spending." }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let devices = try await DeviceRecord.query(on: app.db).sort(\.$createdAt).all()
        let jobs = try await JobRecord.query(on: app.db).all()
        let grants = try await VoiceGrantRecord.query(on: app.db).all()
        if devices.isEmpty { context.console.print("No devices registered yet."); return }
        context.console.print(
            pad("DEVICE", 38) + pad("PLAN", 11) + pad("REGISTERED", 22) + pad("LAST SEEN", 22) + pad("JOBS", 6) + pad("COST", 11) + "VOICES")
        for d in devices {
            let id = try d.requireID()
            let mine = jobs.filter { $0.deviceID == id }
            let voices = grants.filter { $0.deviceID == id }.map { "\($0.provider)/\($0.voiceID) (\($0.label))" }
            context.console.print(
                pad(id.uuidString.lowercased(), 38) + pad(d.plan, 11) + pad(shortDate(d.createdAt), 22)
                    + pad(shortDate(d.lastSeenAt), 22) + pad(String(mine.count), 6)
                    + pad(usd(mine.reduce(0) { $0 + $1.costUSD }), 11) + (voices.isEmpty ? "-" : voices.joined(separator: ", ")))
        }
    }
}

struct SetPlanCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Argument(name: "device") var device: String
        @Argument(name: "plan", help: "standard or unlimited") var plan: String
    }

    var help: String { "Sets a device's plan: standard (allowance checked) or unlimited." }

    func run(using context: CommandContext, signature: Signature) async throws {
        guard let plan = Plan(rawValue: signature.plan) else { throw CommandError("The plan must be standard or unlimited.") }
        let d = try await device(signature.device, context.application)
        d.plan = plan.rawValue
        try await d.save(on: context.application.db)
        context.console.print("Device \(signature.device) is now \(plan.rawValue).")
    }
}

struct GrantVoiceCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Argument(name: "device") var device: String
        @Argument(name: "provider", help: "gemini or elevenlabs") var provider: String
        @Argument(name: "voice", help: "the provider's voice id") var voice: String
        @Argument(name: "label", help: "the name shown on the phone") var label: String
    }

    var help: String { "Lets one device use an extra voice (for example your own ElevenLabs voice)." }

    func run(using context: CommandContext, signature: Signature) async throws {
        guard let provider = VoiceProviderID(rawValue: signature.provider) else {
            throw CommandError("The provider must be gemini or elevenlabs.")
        }
        if let problem = VoiceCatalog.idProblem(provider, signature.voice) { throw CommandError(problem) }
        let app = context.application
        let d = try await device(signature.device, app)
        let id = try d.requireID()
        if let existing = try await VoiceGrantRecord.query(on: app.db).filter(\.$deviceID == id)
            .filter(\.$provider == provider.rawValue).filter(\.$voiceID == signature.voice).first()
        {
            existing.label = signature.label
            try await existing.save(on: app.db)
        } else {
            try await VoiceGrantRecord(
                deviceID: id, provider: provider, voiceID: signature.voice, label: signature.label, createdAt: Date()
            ).create(on: app.db)
        }
        context.console.print("Granted \(provider.rawValue)/\(signature.voice) (\(signature.label)) to \(signature.device).")
        context.console.print("Run `generate-samples` to make its samples.")
    }
}

struct RevokeVoiceCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Argument(name: "device") var device: String
        @Argument(name: "provider") var provider: String
        @Argument(name: "voice") var voice: String
    }

    var help: String { "Removes an extra voice from a device." }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let d = try await device(signature.device, app)
        let query = VoiceGrantRecord.query(on: app.db).filter(\.$deviceID == (try d.requireID()))
            .filter(\.$provider == signature.provider).filter(\.$voiceID == signature.voice)
        let count = try await query.count()
        try await query.delete()
        context.console.print(count > 0 ? "Revoked \(signature.provider)/\(signature.voice)." : "That device had no such voice.")
    }
}

/// Aggregates for the usage report.
public struct UsageReport: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public var jobs: Int
        public var totalUSD: Double
        public var averageUSD: Double { jobs == 0 ? 0 : totalUSD / Double(jobs) }
        public var averageMilliseconds: Int
    }

    /// Kind -> line, over all devices. "live" counts turns (from the usage rows; live turns have no jobs).
    public var byKind: [String: Line]
    /// Device -> kind -> line.
    public var byDevice: [UUID: [String: Line]]
    public var overall: Line
    /// Stage ("understand", "render", "back-translation", "drift-check", "speech") -> (calls, total USD).
    public var byStage: [String: (calls: Int, totalUSD: Double)]

    public static func == (a: UsageReport, b: UsageReport) -> Bool {
        a.byKind == b.byKind && a.byDevice == b.byDevice && a.overall == b.overall
            && a.byStage.mapValues { "\($0.calls)/\($0.totalUSD)" } == b.byStage.mapValues { "\($0.calls)/\($0.totalUSD)" }
    }

    /// Finished jobs only (running ones have no summary yet).
    public static func build(on db: any Database, device: UUID? = nil, since: Date? = nil) async throws -> UsageReport {
        var jobsQuery = JobRecord.query(on: db).filter(\.$status != JobStatus.running.rawValue)
        var callsQuery = UsageCallRecord.query(on: db)
        if let device {
            jobsQuery = jobsQuery.filter(\.$deviceID == device)
            callsQuery = callsQuery.filter(\.$deviceID == device)
        }
        if let since {
            jobsQuery = jobsQuery.filter(\.$createdAt >= since)
            callsQuery = callsQuery.filter(\.$createdAt >= since)
        }
        let jobs = try await jobsQuery.all()
        func line(_ js: [JobRecord]) -> Line {
            Line(
                jobs: js.count, totalUSD: js.reduce(0) { $0 + $1.costUSD },
                averageMilliseconds: js.isEmpty ? 0 : js.reduce(0) { $0 + $1.milliseconds } / js.count)
        }
        var byKind: [String: Line] = [:]
        for (kind, js) in Dictionary(grouping: jobs, by: \.kind) { byKind[kind] = line(js) }
        var byDevice: [UUID: [String: Line]] = [:]
        for (d, js) in Dictionary(grouping: jobs, by: \.deviceID) {
            byDevice[d] = Dictionary(grouping: js, by: \.kind).mapValues(line)
        }
        var byStage: [String: (calls: Int, totalUSD: Double)] = [:]
        let calls = try await callsQuery.all()
        for c in calls {
            let key = c.jobKind == "sample" || c.jobKind == LiveService.usageKind ? "\(c.jobKind):\(c.stage)" : c.stage
            let prev = byStage[key] ?? (0, 0)
            byStage[key] = (prev.calls + 1, prev.totalUSD + c.costUSD)
        }
        // Live conversations have no job rows: one "job" per turn, costing its turn call plus the
        // speech that followed; the time is the turn call's.
        func liveLine(_ cs: [UsageCallRecord]) -> Line? {
            let live = cs.filter { $0.jobKind == LiveService.usageKind }
            let turns = live.filter { $0.stage == LiveService.turnLabel }
            guard !live.isEmpty else { return nil }
            return Line(
                jobs: turns.count, totalUSD: live.reduce(0) { $0 + $1.costUSD },
                averageMilliseconds: turns.isEmpty ? 0 : turns.reduce(0) { $0 + $1.milliseconds } / turns.count)
        }
        var overall = line(jobs)
        if let live = liveLine(calls) {
            byKind[LiveService.usageKind] = live
            let total = overall.jobs + live.jobs
            overall = Line(
                jobs: total, totalUSD: overall.totalUSD + live.totalUSD,
                averageMilliseconds: total == 0
                    ? 0 : (overall.averageMilliseconds * overall.jobs + live.averageMilliseconds * live.jobs) / total)
        }
        for (d, cs) in Dictionary(grouping: calls.filter { $0.deviceID != nil }, by: { $0.deviceID! }) {
            if let live = liveLine(cs) { byDevice[d, default: [:]][LiveService.usageKind] = live }
        }
        return UsageReport(byKind: byKind, byDevice: byDevice, overall: overall, byStage: byStage)
    }
}

struct UsageCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Option(name: "device", help: "only this device") var device: String?
        @Option(name: "since", help: "only from this day (YYYY-MM-DD, UTC)") var since: String?
    }

    var help: String { "Shows average and total provider cost per job kind, per device and overall." }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        var deviceID: UUID?
        if let d = signature.device { deviceID = try await device(d, app).requireID() }
        var since: Date?
        if let s = signature.since {
            guard let day = PriceEntry.day(s) else { throw CommandError("--since must be YYYY-MM-DD.") }
            since = day
        }
        let report = try await UsageReport.build(on: app.db, device: deviceID, since: since)
        let c = context.console
        func row(_ name: String, _ l: UsageReport.Line) -> String {
            pad(name, 14) + pad(String(l.jobs), 7) + pad(usd(l.averageUSD), 12) + pad(usd(l.totalUSD), 12) + "\(l.averageMilliseconds) ms"
        }
        let header = pad("KIND", 14) + pad("JOBS", 7) + pad("AVG COST", 12) + pad("TOTAL", 12) + "AVG TIME"
        c.print("Overall")
        c.print(header)
        for kind in report.byKind.keys.sorted() { c.print(row(kind, report.byKind[kind]!)) }
        c.print(row("all", report.overall))
        for d in report.byDevice.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            c.print("")
            c.print("Device \(d.uuidString.lowercased())")
            c.print(header)
            let lines = report.byDevice[d]!
            for kind in lines.keys.sorted() { c.print(row(kind, lines[kind]!)) }
        }
        if !report.byStage.isEmpty {
            c.print("")
            c.print(pad("PROVIDER CALL", 26) + pad("CALLS", 7) + "TOTAL")
            for stage in report.byStage.keys.sorted() {
                let s = report.byStage[stage]!
                c.print(pad(stage, 26) + pad(String(s.calls), 7) + usd(s.totalUSD))
            }
        }
    }
}
