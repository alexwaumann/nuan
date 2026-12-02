import Foundation

/// A failed server call: an error answer (`code` from the contract), or no answer at all
/// (`unreachable`). `errorDescription` is the wording to show.
public struct ServerError: Error, LocalizedError, Sendable, Equatable {
    /// The contract's error code ("allowance_exhausted", "rate_limited", ...), or one of the local
    /// codes below.
    public var code: String
    /// The server's own message (or a local one). Shown only where `ServerMessages` has no wording.
    public var serverMessage: String
    /// HTTP status; 0 when there was no answer.
    public var status: Int
    /// From `Retry-After`, in seconds.
    public var retryAfter: TimeInterval?

    public init(code: String, message: String = "", status: Int = 0, retryAfter: TimeInterval? = nil) {
        self.code = code
        serverMessage = message
        self.status = status
        self.retryAfter = retryAfter
    }

    // Local codes.
    /// No answer: offline, the host is unknown or refused, timed out.
    public static let unreachableCode = "unreachable"
    /// An answer that is not what the contract says (not JSON, wrong shape, a result that does not open).
    public static let badResponseCode = "bad_response"
    /// The server lost the job several times in a row.
    public static let jobLostCode = "job_lost"

    public static func unreachable(_ detail: String = "") -> ServerError {
        ServerError(code: unreachableCode, message: detail)
    }

    public static func badResponse(_ detail: String) -> ServerError {
        ServerError(code: badResponseCode, message: detail)
    }

    /// No answer from the server: worth trying again when the connection is back.
    public var isUnreachable: Bool { code == Self.unreachableCode }

    /// The job was certainly not created (the server answered with an error before creating it).
    public var refusedBeforeCreating: Bool { status >= 400 && status < 500 }

    public var errorDescription: String? { ServerMessages.text(for: self) }
}

/// What the app says for server errors, in the app's wording.
public enum ServerMessages {
    public static let unreachable = "Can't reach Nuan's server. Check your internet connection and try again."
    public static let allowanceUsed =
        "This iPhone has used its Nuan allowance for this month. It starts again at the beginning of next month."
    public static let rateLimited = "Nuan is getting a lot of requests from this iPhone. Wait a minute, then try again."
    public static let tooManyJobs = "Nuan is already working on 3 messages. Wait for one to finish, then try again."
    public static let serverBusy = "Nuan's server is busy right now. Try again in a moment."
    public static let notRegistered = "This iPhone couldn't sign in to Nuan's server. Try again in a moment."
    public static let voiceNotAllowed = "That voice isn't available any more. Pick another one in Settings > Voice."
    public static let speechUnavailable = "Voices from that service aren't available right now. Pick another voice in Settings > Voice."
    public static let jobLost = "Nuan's server restarted while working on this. Tap Try again."
    public static let badResponse = "Nuan's server sent an answer the app can't read. Try again; if it keeps happening, update the app."
    public static let internalError = "Something went wrong on Nuan's server. Try again."
    public static let sampleMissing = "There is no sample for this voice in this language yet."
    public static let liveBusy = "Nuan is still working on the last turn. Wait a moment, then try again."
    public static let providerBusy = "The translation service is busy right now. Try again in a moment."

    static func text(for e: ServerError) -> String {
        switch e.code {
        case ServerError.unreachableCode: return unreachable
        case ServerError.badResponseCode: return badResponse
        case ServerError.jobLostCode: return jobLost
        case "allowance_exhausted": return allowanceUsed
        case "rate_limited": return rateLimited
        case "too_many_jobs": return tooManyJobs
        case "server_busy": return serverBusy
        case "unauthorized", "unknown_device", "challenge_invalid", "signature_invalid", "device_exists", "attestation_failed":
            return notRegistered
        case "voice_not_allowed": return voiceNotAllowed
        case "speech_unavailable": return speechUnavailable
        case "sample_missing": return sampleMissing
        case "internal_error": return internalError
        case "too_many_requests": return liveBusy
        case "provider_unavailable": return providerBusy
        default:
            // Validation answers (audio too long, unsupported audio, ...) carry wording made for people.
            if !e.serverMessage.isEmpty, e.status >= 400, e.status < 500 { return e.serverMessage }
            return e.status >= 500 ? internalError : (e.serverMessage.isEmpty ? internalError : e.serverMessage)
        }
    }

    /// Whether trying again later could help (not for allowance, refused input or voice problems).
    public static func isRetryable(_ e: ServerError) -> Bool {
        switch e.code {
        case "allowance_exhausted", "voice_not_allowed", "invalid_request", "invalid_intent", "unsupported_language",
            "audio_unreadable", "audio_too_large", "audio_too_long", "unsupported_audio", "request_too_large":
            false
        default:
            true
        }
    }
}
