import TranslateCore

/// User-facing wording that callers may need to recognise (the share extension shows its own text
/// for a missing key and for offline). Other messages are built inline and match
/// server/src/providers/gemini.ts.
public enum GeminiMessages {
    public static let missingKey = "Add your Gemini API key in Settings first."
    public static let rejectedKey = "Your Gemini API key was rejected. Update it in Settings."
    public static let offline = "No internet connection. Check your connection and try again."
    public static let tooLarge = "Request too large for the model (over 20 MB). Try a shorter recording."
}

/// What kind of failure an error thrown by this module is, for callers that word it differently.
public enum GeminiErrorKind: Sendable, Equatable {
    case missingKey, rejectedKey, offline, other

    public init(_ error: any Error) {
        guard let error = error as? ProviderError else { self = .other; return }
        switch error.message {
        case GeminiMessages.missingKey: self = .missingKey
        case GeminiMessages.rejectedKey: self = .rejectedKey
        case GeminiMessages.offline: self = .offline
        default: self = .other
        }
    }
}
