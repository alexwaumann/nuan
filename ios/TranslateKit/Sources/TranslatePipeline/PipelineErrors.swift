import Foundation
import TranslateCore
import TranslateGemini
import TranslateStore

/// A refused action or a failed stage, with user-facing wording (server `HttpError`).
public struct PipelineError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// Bad input (server 400).
        case invalid
        /// No such message / voice (server 404).
        case notFound
        /// Not possible right now, e.g. still being processed (server 409).
        case conflict
        /// The needed file is gone (server 410).
        case gone
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// The wording used by the pipeline (server/src/pipeline/index.ts and server/src/http/app.ts, plus
/// the iOS-only recovery messages from ios/PLAN.md).
public enum PipelineMessages {
    public static let messageNotFound = "Message not found"
    public static let unknownContact = "Unknown contactId."
    public static let nothingToCreate = "Provide text or an audio/video file."
    public static let stillProcessing = "This message is still being processed."
    public static let intentNotReady = "The intent is not ready yet."
    public static let sourceAudioPurged =
        "The source audio is no longer stored (retention), so it cannot be analyzed again."
    /// The server's "original upload is gone" in this app's terms: the shared-in file disappeared
    /// before it was processed.
    public static let originalGone =
        "The original file is gone (it was removed before it could be processed). Please share it again."
    public static let nothingToUnderstand = "Nothing to understand: no audio and no text."
    public static let interrupted = "Interrupted before it finished. Tap Try again."
    public static let unknownVoice = "Unknown voice."
    public static let ttsTooLong = "Text is too long for speech generation."
    public static func speechFailed(_ detail: String) -> String { "Speech generation failed: \(detail)" }
    public static func cardFailed(_ detail: String) -> String { "Video card failed: \(detail)" }
    public static func automaticRenderFailed(_ detail: String) -> String { "Automatic render failed: \(detail)" }
    public static func backTranslationUnavailable(_ detail: String) -> String { "Back-translation unavailable: \(detail)" }
    public static func driftCheckUnavailable(_ detail: String) -> String { "Drift check unavailable: \(detail)" }
    /// The sentence `generateValidated` appends for its single corrective retry.
    public static func retrySuffix(_ problem: String) -> String {
        "\n\nYour previous answer was rejected: \(problem). Return a single JSON object that matches the schema exactly."
    }
    public static func invalidTwice(label: String, problem: String) -> String {
        "The model returned an invalid \(label) result twice (\(problem))."
    }
}

/// Text to show for any error (server `userMessage`).
public func userMessage(_ error: any Error) -> String {
    switch error {
    case let e as PipelineError: return e.message
    case let e as ProviderError: return e.message
    case let e as MediaError: return e.message
    case let e as StoreError: return e.message
    case let e as UnsupportedLanguageError: return e.message
    case let e as ValidationError: return e.summary
    case let e as IntentEditError: return e.message
    default:
        let text = (error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
        return text.isEmpty ? "Unexpected error" : text
    }
}

/// Whether `error` means "stop, the work was cancelled" (leave the message resumable).
func isCancellation(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    if let e = error as? URLError, e.code == .cancelled { return true }
    return Task.isCancelled
}
