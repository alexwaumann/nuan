import Foundation
import TranslateCore

/// Identifies one background activity started by `BackgroundActivity.begin`.
public struct BackgroundActivityToken: Sendable, Hashable {
    public let id: UUID
    public let messageId: String

    public init(id: UUID = UUID(), messageId: String) {
        self.id = id
        self.messageId = messageId
    }
}

/// Hooks the job runner calls around each job, so the app can keep it running in the background
/// (`BGContinuedProcessingTaskRequest`, falling back to `beginBackgroundTask`) without this package
/// importing UIKit. Calls come from arbitrary threads. When the system expires the activity, the
/// app should call `JobRunner.cancel(_:)` for `token.messageId`: the message stays resumable.
public protocol BackgroundActivity: Sendable {
    /// A job is starting. `userInitiated` is false for jobs re-enqueued by `Pipeline.recover()`.
    /// Return nil when nothing was started.
    func begin(messageId: String, title: String, userInitiated: Bool) -> BackgroundActivityToken?
    /// The job moved to another stage.
    func update(_ token: BackgroundActivityToken, stage: Stage.Key)
    /// The job ended (finished, failed, cancelled or lost its lease).
    func end(_ token: BackgroundActivityToken, outcome: JobOutcome)
}

/// Does nothing (tests, previews, the share extension).
public struct NoBackgroundActivity: BackgroundActivity {
    public init() {}
    public func begin(messageId: String, title: String, userInitiated: Bool) -> BackgroundActivityToken? { nil }
    public func update(_ token: BackgroundActivityToken, stage: Stage.Key) {}
    public func end(_ token: BackgroundActivityToken, outcome: JobOutcome) {}
}
