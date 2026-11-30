import Fluent
import Foundation
import TranslateCore
import Vapor

/// Pre-generates voice samples into `<data>/samples`, so playing one never calls a provider.
public enum SampleGenerator {
    public struct Target: Sendable, Hashable {
        public var provider: VoiceProviderID
        public var voice: String
    }

    public struct Report: Sendable, Equatable {
        public var generated: [String] = []
        public var skipped: [String] = []
        public var failed: [String] = []
    }

    /// Every catalog voice, plus granted voices when `grants` is set, for every language.
    public static func run(ctx: NuanContext, db: any Database, includeGrants: Bool, force: Bool) async throws -> Report {
        var targets = ctx.catalog.voices.map { Target(provider: $0.provider, voice: $0.id) }
        if includeGrants {
            for g in try await VoiceGrantRecord.query(on: db).all() {
                if let p = VoiceProviderID(rawValue: g.provider) { targets.append(Target(provider: p, voice: g.voiceID)) }
            }
        }
        var seen = Set<Target>()
        targets = targets.filter { seen.insert($0).inserted }
        let sink = UsageSink(db: db, prices: ctx.prices, owner: .init(deviceID: nil, jobID: nil, kind: "sample"), log: ctx.log)
        let recorder = UsageRecorder(onRecord: { sink.add($0) })
        var report = Report()
        for t in targets {
            for lang in Languages.all {
                let name = "\(t.provider.rawValue)/\(t.voice)/\(lang.code)"
                let file = VoiceService.sampleFile(ctx, t.provider, t.voice, lang.code)
                if !force, FileManager.default.fileExists(atPath: file.path) {
                    report.skipped.append(name)
                    continue
                }
                guard let provider = ctx.providers.speech[t.provider] else {
                    report.failed.append("\(name) (provider not configured)")
                    continue
                }
                do {
                    let request = SpeechRequest(
                        text: lang.voiceSampleText, style: "natural, relaxed, conversational", voice: t.voice, lang: lang.code)
                    let wav = try await ProviderUsage.$recorder.withValue(recorder) { try await provider.synthesize(request) }
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try wav.write(to: file, options: .atomic)
                    report.generated.append(name)
                    ctx.log.log(.info, .sampleGenerated, [.provider: .code(t.provider.rawValue), .voice: .code(t.voice), .lang: .code(lang.code)])
                } catch {
                    report.failed.append("\(name) (\(stageMessageShort(error)))")
                    ctx.log.log(.warning, .sampleFailed, [.provider: .code(t.provider.rawValue), .voice: .code(t.voice), .lang: .code(lang.code)])
                }
            }
        }
        await sink.flush()
        return report
    }

    static func stageMessageShort(_ error: any Error) -> String {
        String((error as? ProviderError)?.message.prefix(160) ?? "\(type(of: error))")
    }
}

struct GenerateSamplesCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Flag(name: "force", help: "regenerate samples that already exist") var force: Bool
        @Flag(name: "grants", help: "also make samples for voices granted to devices") var grants: Bool
    }

    var help: String { "Generates voice samples for the catalog (and granted voices) in every language." }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let report = try await SampleGenerator.run(ctx: app.nuan, db: app.db, includeGrants: signature.grants, force: signature.force)
        for g in report.generated { context.console.print("made     \(g)") }
        for f in report.failed { context.console.print("FAILED   \(f)") }
        context.console.print(
            "\(report.generated.count) made, \(report.skipped.count) already there, \(report.failed.count) failed. Files: \(app.nuan.samplesDirectory.path)")
    }
}
