import Foundation
import TranslateCore
import TranslateStore

/// How a job ended.
public enum JobOutcome: Sendable, Equatable {
    /// Every stage that had work ran. The message is ready, or a render failed and its error is on
    /// the message (`Automatic render failed: ...`).
    case finished
    /// The message was marked failed with this error.
    case failed(String)
    /// Left resumable on purpose with this error (offline in the share extension); the app finishes
    /// it later through `Pipeline.recover()`.
    case deferred(String)
    /// Cancelled (user delete, `cancel`, system expiry). The message is resumable.
    case cancelled
    /// Lease renewal failed (another process took over or the database was unavailable); the job
    /// stopped. The message is resumable.
    case leaseLost
    /// Not run: another live process holds the lease, or the message is gone.
    case skipped
}

/// Lease timing (by default 30 s, renewed every 10 s).
public struct LeaseTiming: Sendable, Equatable {
    public var duration: TimeInterval
    public var renewInterval: TimeInterval

    public init(duration: TimeInterval = AppDatabase.leaseDuration, renewInterval: TimeInterval = AppDatabase.leaseRenewInterval) {
        self.duration = duration
        self.renewInterval = renewInterval
    }

    public static let standard = LeaseTiming()
}

/// Given to the work of one job.
public struct JobContext: Sendable {
    public let messageId: String
    let onStage: @Sendable (Stage.Key) -> Void

    public init(messageId: String, onStage: @escaping @Sendable (Stage.Key) -> Void = { _ in }) {
        self.messageId = messageId
        self.onStage = onStage
    }

    /// Reports the stage to the background activity.
    public func stage(_ key: Stage.Key) { onStage(key) }
}

/// Runs at most `maxConcurrent` jobs at once, one per message. Each job claims the message's
/// cross-process lease first (and is skipped when another live owner holds it), renews it every
/// `timing.renewInterval`, stops when renewal fails, and releases it at the end.
public actor JobRunner {
    /// The work for one message. Returns the outcome; throws only when cancelled.
    public typealias Work = @Sendable (_ messageId: String, _ context: JobContext) async throws -> JobOutcome

    /// "app" or "ext:<uuid>".
    public nonisolated let owner: String
    public nonisolated let maxConcurrent: Int
    public nonisolated let timing: LeaseTiming

    let database: AppDatabase
    let clock: @Sendable () -> Date
    let background: any BackgroundActivity
    let title: @Sendable (String) -> String
    let work: Work

    private struct Job {
        let token: UUID
        let task: Task<JobOutcome, Never>
    }

    private var jobs: [String: Job] = [:]
    private var outcomes: [String: JobOutcome] = [:]
    private var running = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    public init(
        database: AppDatabase,
        owner: String,
        maxConcurrent: Int = 3,
        timing: LeaseTiming = .standard,
        clock: @escaping @Sendable () -> Date = { Date() },
        background: any BackgroundActivity = NoBackgroundActivity(),
        title: @escaping @Sendable (String) -> String = { _ in "Translating a message" },
        work: @escaping Work
    ) {
        self.database = database
        self.owner = owner
        self.maxConcurrent = max(1, maxConcurrent)
        self.timing = timing
        self.clock = clock
        self.background = background
        self.title = title
        self.work = work
    }

    // MARK: Public API

    /// Starts a job for the message unless one is already running in this process.
    /// Returns false when one was already running.
    @discardableResult
    public func enqueue(_ messageId: String, userInitiated: Bool = true) -> Bool {
        guard jobs[messageId] == nil else { return false }
        let token = UUID()
        let task = Task<JobOutcome, Never> {
            let outcome = await self.execute(messageId, userInitiated: userInitiated)
            self.finished(messageId, token: token, outcome: outcome)
            return outcome
        }
        jobs[messageId] = Job(token: token, task: task)
        return true
    }

    /// Whether this process has a job (running or waiting for a slot) for the message.
    public func isBusy(_ messageId: String) -> Bool { jobs[messageId] != nil }

    /// Ids of messages with a job in this process.
    public var busyMessageIds: Set<String> { Set(jobs.keys) }

    /// The outcome of the last finished job for the message in this process.
    public func lastOutcome(_ messageId: String) -> JobOutcome? { outcomes[messageId] }

    /// Waits for the message's job; returns its outcome (or the last one, nil when none ran).
    @discardableResult
    public func settle(_ messageId: String) async -> JobOutcome? {
        if let job = jobs[messageId] { return await job.task.value }
        return outcomes[messageId]
    }

    /// Waits until no job is left (including jobs started while waiting).
    public func settleAll() async {
        while let job = jobs.values.first {
            _ = await job.task.value
        }
    }

    /// Cancels the message's job and waits for it to stop. The message stays resumable.
    public func cancel(_ messageId: String) async {
        guard let job = jobs[messageId] else { return }
        job.task.cancel()
        _ = await job.task.value
    }

    /// Cancels every job and waits (app suspension, extension dismissal). Messages stay resumable.
    public func cancelAll() async {
        let all = Array(jobs.values)
        for job in all { job.task.cancel() }
        for job in all { _ = await job.task.value }
    }

    // MARK: Internals

    private func finished(_ messageId: String, token: UUID, outcome: JobOutcome) {
        if jobs[messageId]?.token == token { jobs[messageId] = nil }
        outcomes[messageId] = outcome
    }

    private nonisolated func execute(_ messageId: String, userInitiated: Bool) async -> JobOutcome {
        guard await acquireSlot() else { return .cancelled }
        let outcome = await runClaimed(messageId, userInitiated: userInitiated)
        await releaseSlot()
        return outcome
    }

    private nonisolated func runClaimed(_ messageId: String, userInitiated: Bool) async -> JobOutcome {
        if Task.isCancelled { return .cancelled }
        let claimed: Bool
        do {
            claimed = try database.messages.claim(messageId, owner: owner, now: clock(), duration: timing.duration)
        } catch {
            return Task.isCancelled ? .cancelled : .skipped
        }
        guard claimed else { return .skipped }

        let background = self.background
        let token = background.begin(messageId: messageId, title: title(messageId), userInitiated: userInitiated)
        let context = JobContext(messageId: messageId) { stage in
            if let token { background.update(token, stage: stage) }
        }

        enum Piece: Sendable {
            case work(JobOutcome)
            case leaseLost
            case renewerStopped
        }
        let work = self.work
        let database = self.database
        let owner = self.owner
        let timing = self.timing
        let clock = self.clock

        let outcome = await withTaskGroup(of: Piece.self) { group -> JobOutcome in
            group.addTask {
                do {
                    return .work(try await work(messageId, context))
                } catch {
                    return .work(isCancellation(error) ? .cancelled : .failed(userMessage(error)))
                }
            }
            group.addTask {
                while true {
                    do {
                        try await Task.sleep(for: .milliseconds(Int(timing.renewInterval * 1000)))
                    } catch {
                        return .renewerStopped
                    }
                    do {
                        let renewed = try database.messages.renew(
                            messageId, owner: owner, now: clock(), duration: timing.duration)
                        if !renewed { return .leaseLost }
                    } catch {
                        // The database is unavailable (e.g. suspended): try again next time; the lease
                        // simply expires if this keeps failing.
                        if Task.isCancelled { return .renewerStopped }
                    }
                }
            }
            var result: JobOutcome = .cancelled
            var lost = false
            while let piece = await group.next() {
                switch piece {
                case .work(let o):
                    result = o
                    group.cancelAll()
                case .leaseLost:
                    lost = true
                    group.cancelAll()
                case .renewerStopped:
                    break
                }
            }
            return lost && result == .cancelled ? .leaseLost : result
        }

        try? database.messages.release(messageId, owner: owner)
        if let token { background.end(token, outcome: outcome) }
        return outcome
    }

    /// Waits for a free slot. False when cancelled while waiting.
    private func acquireSlot() async -> Bool {
        if Task.isCancelled { return false }
        if running < maxConcurrent {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Hands the slot to the next waiter, or frees it.
    private func releaseSlot() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: i).continuation.resume(returning: false)
    }
}
