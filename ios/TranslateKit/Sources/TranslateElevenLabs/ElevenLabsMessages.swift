import Foundation
import TranslateCore

/// TranslateElevenLabs: the optional ElevenLabs voice provider (text to speech, voice list, plan and
/// credits). Gemini stays the only provider for understanding and writing. Mirrors TranslateGemini:
/// ephemeral session, the key read per request and never logged or shown, retries on 429 / 5xx /
/// network errors, short user-facing errors.
public enum TranslateElevenLabsModule {
    public static let name = "TranslateElevenLabs"
    public static let dependsOn = ["TranslateCore"]
}

/// User-facing wording. Callers compare against these to recognise a failure (see `ElevenLabsErrorKind`).
public enum ElevenLabsMessages {
    public static let missingKey = "Add your ElevenLabs API key in Settings to generate audio with ElevenLabs."
    public static let missingVoice = "Pick an ElevenLabs voice in Settings."
    public static let rejectedKey = "Your ElevenLabs API key was rejected. Update it in Settings."
    public static let outOfCredits = "You're out of ElevenLabs credits for this month."
    public static let voiceGone = "This voice is no longer in your ElevenLabs account. Pick another in Settings."
    public static let offline = "No internet connection. Check your connection and try again."
    public static let busy = "ElevenLabs is busy right now. Try again in a moment."
    public static let unexpectedAudio = "ElevenLabs returned audio in an unexpected format."

    /// "Your ElevenLabs key doesn't have permission for this (text to speech)."
    public static func missingPermission(_ permission: String?) -> String {
        guard let permission, !permission.isEmpty else { return "Your ElevenLabs key doesn't have permission for this." }
        return "Your ElevenLabs key doesn't have permission for this (\(ElevenLabsPermission.displayName(permission)))."
    }

    public static func unknownModel(_ model: String) -> String {
        "ElevenLabs doesn't offer the model \"\(model)\". Check Settings > Advanced > Models."
    }

    public static func unsupportedLanguage(model: String) -> String {
        "The ElevenLabs model \"\(model)\" can't speak this language. Use eleven_v4 (Settings > Advanced > Models)."
    }

    public static func timedOut(_ label: String) -> String { "ElevenLabs took too long to answer (\(label))." }

    public static func serverError(_ status: Int) -> String {
        "ElevenLabs had a problem (error \(status)). Try again later."
    }
}

/// ElevenLabs API key permissions the app uses, and how they read in messages.
public enum ElevenLabsPermission {
    public static let textToSpeech = "text_to_speech"
    public static let voicesRead = "voices_read"
    public static let userRead = "user_read"
    public static let modelsRead = "models_read"

    /// "text to speech", "voices: read", ... (as on the ElevenLabs key page: a resource and its access).
    public static func displayName(_ permission: String) -> String {
        switch permission {
        case textToSpeech: "text to speech"
        case voicesRead: "voices: read"
        case userRead: "user: read"
        case modelsRead: "models: read"
        default: permission.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// What kind of failure an error from this module is.
public enum ElevenLabsErrorKind: Sendable, Equatable {
    case missingKey, missingVoice, rejectedKey, missingPermission, outOfCredits, voiceGone, offline, other

    public init(_ error: any Error) {
        guard let error = error as? ProviderError else { self = .other; return }
        switch error.message {
        case ElevenLabsMessages.missingKey: self = .missingKey
        case ElevenLabsMessages.missingVoice: self = .missingVoice
        case ElevenLabsMessages.rejectedKey: self = .rejectedKey
        case ElevenLabsMessages.outOfCredits: self = .outOfCredits
        case ElevenLabsMessages.voiceGone: self = .voiceGone
        case ElevenLabsMessages.offline: self = .offline
        default:
            self = error.message.hasPrefix("Your ElevenLabs key doesn't have permission") ? .missingPermission : .other
        }
    }
}

/// ElevenLabs voice ids are short alphanumeric strings ("CwhRBWXzGAHq8TQ4Fs17"). Anything else is
/// refused before it reaches a URL path.
public enum ElevenLabsVoiceID {
    public static func isValid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }
}
