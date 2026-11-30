import Foundation
import TranslateCore
import TranslateServerClient
import TranslateStages
import TranslateStore

/// A refused action or a failed stage, with user-facing wording.
public struct PipelineError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// Bad input.
        case invalid
        /// No such message / voice.
        case notFound
        /// Not possible right now, e.g. still being processed.
        case conflict
        /// The needed file is gone.
        case gone
        /// The server job failed; the message is the job's own.
        case server
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// The wording used by the pipeline, including the recovery messages for interrupted jobs.
public enum PipelineMessages {
    public static let messageNotFound = "Message not found"
    public static let unknownContact = "Unknown contactId."
    public static let nothingToCreate = "Provide text or an audio/video file."
    public static let stillProcessing = "This message is still being processed."
    public static let intentNotReady = "The intent is not ready yet."
    public static let sourceAudioPurged =
        "The source audio is no longer stored (retention), so it cannot be analyzed again."
    /// The shared-in file disappeared before it was processed.
    public static let originalGone =
        "The original file is gone (it was removed before it could be processed). Please share it again."
    public static let nothingToUnderstand = "Nothing to understand: no audio and no text."
    public static let interrupted = "Interrupted before it finished. Tap Try again."
    public static let unknownVoice = "Unknown voice."
    /// ElevenLabs is chosen in Settings but no ElevenLabs voice is.
    public static let pickVoice = "Pick an ElevenLabs voice in Settings > Voice."
    public static let ttsTooLong = StageMessages.ttsTooLong
    public static func speechFailed(_ detail: String) -> String { StageMessages.speechFailed(detail) }
    public static func cardFailed(_ detail: String) -> String { "Video card failed: \(detail)" }
    public static func automaticRenderFailed(_ detail: String) -> String { "Automatic render failed: \(detail)" }
    public static func backTranslationUnavailable(_ detail: String) -> String { StageMessages.backTranslationUnavailable(detail) }
    public static func driftCheckUnavailable(_ detail: String) -> String { StageMessages.driftCheckUnavailable(detail) }
    /// The sentence `generateValidated` appends for its single corrective retry.
    public static func retrySuffix(_ problem: String) -> String { StageMessages.retrySuffix(problem) }
    public static func invalidTwice(label: String, problem: String) -> String {
        StageMessages.invalidTwice(label: label, problem: problem)
    }
}

/// Text to show for any error.
public func userMessage(_ error: any Error) -> String {
    switch error {
    case let e as PipelineError: return e.message
    case let e as ServerError: return e.errorDescription ?? ServerMessages.internalError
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

/// Whether the server could not be reached (the share extension leaves the message for the app).
public func isUnreachable(_ error: any Error) -> Bool {
    (error as? ServerError)?.isUnreachable == true
}

/// Whether `error` means "stop, the work was cancelled" (leave the message resumable).
func isCancellation(_ error: any Error) -> Bool {
    isCancellationError(error)
}
