import BackgroundTasks
import Foundation
import os
import Synchronization
import TranslateCore
import TranslatePipeline
import UIKit

/// Keeps pipeline jobs running when the app leaves the screen (ios/PLAN.md, "Jobs, suspension,
/// recovery").
///
/// Every job gets a `UIApplication.beginBackgroundTask` assertion at once (it covers the first
/// seconds and is the fallback). A user-started job also submits a `BGContinuedProcessingTaskRequest`
/// (strategy `.fail`, so it either runs now or not at all); once the system launches that task the
/// short assertion is released and the task's progress and subtitle follow the job's stages. When
/// the system expires either one, the job is cancelled through the runner: the message stays
/// resumable and `Pipeline.recover()` finishes it on the next activation.
///
/// Continued processing is not supported in the Simulator; there submission fails and the fallback
/// assertion is what runs.
nonisolated final class ContinuedProcessingActivity: BackgroundActivity {
    /// Cancels a message's job (set once the environment exists: `JobRunner.cancel`).
    typealias CancelJob = @Sendable (_ messageId: String) async -> Void

    private struct Entry {
        let messageId: String
        let title: String
        var stage: Stage.Key?
        var backgroundTask: UIBackgroundTaskIdentifier = .invalid
        var continued: ContinuedTask?
        var ended = false
    }

    /// The system's task object; only touched through its thread-safe API (progress, title, completion).
    struct ContinuedTask: @unchecked Sendable {
        let task: BGContinuedProcessingTask
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        var cancelJob: CancelJob?
        var onIdle: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    private let identifierPrefix: String
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Between", category: "background")

    /// - Parameter identifierPrefix: "<bundle prefix>.between.pipeline"; each request gets
    ///   "<prefix>.<uuid>", covered by the wildcard in `BGTaskSchedulerPermittedIdentifiers`.
    init(identifierPrefix: String) {
        self.identifierPrefix = identifierPrefix
    }

    /// Wires the expiration path to the runner and tells the lifecycle when the last job ended.
    func configure(cancelJob: @escaping CancelJob, onIdle: @escaping @Sendable () -> Void) {
        state.withLock {
            $0.cancelJob = cancelJob
            $0.onIdle = onIdle
        }
    }

    /// Number of jobs currently holding background time.
    var activeCount: Int { state.withLock { $0.entries.values.filter { !$0.ended }.count } }

    // MARK: BackgroundActivity

    func begin(messageId: String, title: String, userInitiated: Bool) -> BackgroundActivityToken? {
        let token = BackgroundActivityToken(messageId: messageId)
        state.withLock { $0.entries[token.id] = Entry(messageId: messageId, title: title) }
        DispatchQueue.main.async {
            self.startAssertion(token, title: title)
        }
        if userInitiated { submitContinuedTask(token, title: title) }
        return token
    }

    func update(_ token: BackgroundActivityToken, stage: Stage.Key) {
        let (task, title) = state.withLock { s -> (ContinuedTask?, String) in
            s.entries[token.id]?.stage = stage
            return (s.entries[token.id]?.continued, s.entries[token.id]?.title ?? "")
        }
        if let task { Self.report(stage, title: title, on: task.task) }
    }

    func end(_ token: BackgroundActivityToken, outcome: JobOutcome) {
        let (entry, idle, onIdle) = state.withLock { s -> (Entry?, Bool, (@Sendable () -> Void)?) in
            guard var e = s.entries.removeValue(forKey: token.id) else { return (nil, false, nil) }
            e.ended = true
            return (e, s.entries.isEmpty, s.onIdle)
        }
        guard let entry else { return }
        if let task = entry.continued?.task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: outcome == .finished)
        }
        let assertion = entry.backgroundTask
        DispatchQueue.main.async {
            if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) }
            if idle { onIdle?() }
        }
    }

    // MARK: Fallback assertion

    @MainActor
    private func startAssertion(_ token: BackgroundActivityToken, title: String) {
        // The job may already be over (very fast jobs).
        guard state.withLock({ $0.entries[token.id] != nil }) else { return }
        let id = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
            self?.expire(token, reason: "assertion")
        }
        let stillRunning = state.withLock { s -> Bool in
            guard s.entries[token.id] != nil, s.entries[token.id]?.continued == nil else { return false }
            s.entries[token.id]?.backgroundTask = id
            return true
        }
        if !stillRunning, id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    // MARK: Continued processing

    private func submitContinuedTask(_ token: BackgroundActivityToken, title: String) {
        let identifier = "\(identifierPrefix).\(token.id.uuidString)"
        let scheduler = BGTaskScheduler.shared
        // Continued-processing registrations may happen at any time (not only before launch ends);
        // each job uses a fresh id, so it is registered exactly once.
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.launched(task, for: token)
        }
        guard registered else {
            log.notice("Continued processing: registration refused; using the short background assertion")
            return
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: title, subtitle: Self.subtitle(for: nil))
        request.strategy = .fail
        Task.detached(priority: .utility) { [log] in
            do {
                if #available(iOS 27.0, *) {
                    try await scheduler.submitTaskRequest(request)
                } else {
                    try scheduler.submit(request)
                }
            } catch {
                // Unsupported (Simulator), not permitted, or no room right now: the assertion stays.
                let code = (error as NSError).code
                log.notice("Continued processing not available (code \(code, privacy: .public)); using the short background assertion")
            }
        }
    }

    private func launched(_ task: BGContinuedProcessingTask, for token: BackgroundActivityToken) {
        let found = state.withLock { s -> (assertion: UIBackgroundTaskIdentifier, stage: Stage.Key?, title: String)? in
            guard var e = s.entries[token.id], !e.ended else { return nil }
            e.continued = ContinuedTask(task: task)
            let assertion = e.backgroundTask
            e.backgroundTask = .invalid
            s.entries[token.id] = e
            return (assertion, e.stage, e.title)
        }
        guard let found else {
            // The job finished before the system started the task.
            task.setTaskCompleted(success: true)
            return
        }
        task.expirationHandler = { [weak self] in self?.expire(token, reason: "continued task") }
        task.progress.totalUnitCount = Int64(Self.stageOrder.count)
        Self.report(found.stage, title: found.title, on: task)
        if found.assertion != .invalid {
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(found.assertion) }
        }
    }

    // MARK: Expiry

    /// The system wants the time back: cancel the job (it stays resumable) and give the time back
    /// right away; `end` runs again when the runner reports the cancelled job, which is harmless.
    private func expire(_ token: BackgroundActivityToken, reason: StaticString) {
        let (entry, cancel, idle, onIdle) = state.withLock {
            s -> (Entry?, CancelJob?, Bool, (@Sendable () -> Void)?) in
            guard var e = s.entries.removeValue(forKey: token.id) else { return (nil, s.cancelJob, false, nil) }
            e.ended = true
            return (e, s.cancelJob, s.entries.isEmpty, s.onIdle)
        }
        guard let entry else { return }
        log.notice("Background time expired (\(reason, privacy: .public)); the message will resume later")
        if let cancel {
            let messageId = entry.messageId
            Task.detached { await cancel(messageId) }
        }
        entry.continued?.task.setTaskCompleted(success: false)
        let assertion = entry.backgroundTask
        let finish: @MainActor () -> Void = {
            if idle { onIdle?() }
            if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { finish() }
        } else {
            DispatchQueue.main.async { finish() }
        }
    }

    // MARK: Progress

    static let stageOrder: [Stage.Key] = [.extractingAudio, .understanding, .rendering]

    /// Subtitle on the system's progress UI (the stage labels of the stage list).
    static func subtitle(for stage: Stage.Key?) -> String {
        switch stage {
        case .extractingAudio: "Extracting audio"
        case .understanding: "Understanding"
        case .rendering: "Writing it in their language"
        case .received, nil: "Starting…"
        }
    }

    private static func report(_ stage: Stage.Key?, title: String, on task: BGContinuedProcessingTask) {
        let index = stage.flatMap { stageOrder.firstIndex(of: $0) } ?? 0
        task.progress.completedUnitCount = Int64(index)
        task.updateTitle(title, subtitle: subtitle(for: stage))
    }
}
