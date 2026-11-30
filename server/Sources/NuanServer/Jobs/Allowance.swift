import Fluent
import Foundation
import Synchronization
import TranslateCore

/// The spending allowance of `standard` devices, in provider cost.
public struct AllowanceStatus: Codable, Sendable, Equatable {
    public var limitUSD: Double
    /// Provider cost recorded since `periodStart`.
    public var spentUSD: Double
    /// Estimates held by this device's running jobs.
    public var heldUSD: Double
    /// "month" or "total".
    public var period: String
    public var periodStart: Date

    public var remainingUSD: Double { max(0, limitUSD - spentUSD - heldUSD) }
}

enum Allowance {
    static func periodStart(_ config: ServerConfig, device: DeviceRecord, now: Date) -> Date {
        guard config.plans.allowancePeriod == "month" else { return device.createdAt }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: now)
        return calendar.date(from: parts) ?? now
    }

    /// Nil for `unlimited` devices.
    static func status(_ device: DeviceRecord, config: ServerConfig, on db: any Database, now: Date) async throws -> AllowanceStatus? {
        guard device.planValue == .standard else { return nil }
        let deviceID = try device.requireID()
        let start = periodStart(config, device: device, now: now)
        let spent = try await UsageCallRecord.query(on: db)
            .filter(\.$deviceID == deviceID)
            .filter(\.$createdAt >= start)
            .sum(\.$costUSD) ?? 0
        let held = try await JobRecord.query(on: db)
            .filter(\.$deviceID == deviceID)
            .filter(\.$status == JobStatus.running.rawValue)
            .sum(\.$estimateUSD) ?? 0
        return AllowanceStatus(
            limitUSD: config.plans.standardAllowanceUSD, spentUSD: spent, heldUSD: held,
            period: config.plans.allowancePeriod, periodStart: start)
    }
}

/// Writes each provider call of a job as soon as it is recorded, so a job that is lost mid-way
/// still has its cost on record.
final class UsageSink: Sendable {
    struct Owner: Sendable {
        var deviceID: UUID?
        var jobID: UUID?
        var kind: String
    }

    private let db: any Database
    private let prices: PriceTable
    private let owner: Owner
    private let log: SafeLog
    private let writes = Mutex<[Task<Void, Never>]>([])

    init(db: any Database, prices: PriceTable, owner: Owner, log: SafeLog) {
        self.db = db
        self.prices = prices
        self.owner = owner
        self.log = log
    }

    func add(_ usage: ProviderCallUsage) {
        let record = Self.record(usage, owner: owner, prices: prices)
        if !record.priced {
            log.log(.warning, .priceMissing, [.provider: .code(usage.provider), .model: .code(usage.model)])
        }
        let db = self.db
        let log = self.log
        let task = Task {
            do {
                try await record.create(on: db)
            } catch {
                log.log(.error, .usageWriteFailed, [.stage: .code(usage.label)])
            }
        }
        writes.withLock { $0.append(task) }
    }

    /// Waits for every write started so far.
    func flush() async {
        let pending = writes.withLock { w -> [Task<Void, Never>] in
            defer { w = [] }
            return w
        }
        for t in pending { await t.value }
    }

    static func record(_ u: ProviderCallUsage, owner: Owner, prices: PriceTable) -> UsageCallRecord {
        let r = UsageCallRecord()
        r.deviceID = owner.deviceID
        r.jobID = owner.jobID
        r.jobKind = owner.kind
        r.stage = u.label
        r.provider = u.provider
        r.model = u.model
        r.thinkingLevel = u.thinkingLevel
        r.inputTextTokens = u.inputTextTokens
        r.inputAudioTokens = u.inputAudioTokens
        r.outputTextTokens = u.outputTextTokens
        r.outputAudioTokens = u.outputAudioTokens
        r.thoughtTokens = u.thoughtTokens
        r.totalTokens = u.totalTokens
        r.audioSeconds = u.audioSeconds
        r.characters = u.characters
        r.milliseconds = u.milliseconds
        r.attempts = u.attempts
        r.outcome = u.outcome.rawValue
        r.errorCode = u.errorCode.map { SafeLog.Value.sanitized($0) }
        let cost = prices.cost(of: u)
        r.costUSD = cost ?? 0
        r.priced = cost != nil
        r.createdAt = u.startedAt
        return r
    }
}
