import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Outcome of checking a key during onboarding or from Settings > Test.
public enum KeyValidationResult: Sendable, Equatable {
    case valid
    /// The key works but is over its rate limit; save it anyway.
    case rateLimited
    case invalidKey
    /// 403: the Generative Language API is not enabled for the key's project.
    case apiNotEnabled
    /// 404: the key can't use this model.
    case modelUnavailable(model: String)
    /// Google could not be reached; the UI offers "Save without checking".
    case offline
    /// Any other answer (5xx, an unexpected 4xx); `status` is the HTTP code.
    case failed(status: Int)

    /// Whether the key should be saved.
    public var canSave: Bool {
        switch self {
        case .valid, .rateLimited: return true
        default: return false
        }
    }

    /// Text to show; nil when the key is valid.
    public var message: String? {
        switch self {
        case .valid: return nil
        case .rateLimited: return "The key works but is over its rate limit right now."
        case .invalidKey: return "Google didn't accept that key. Check that you copied all of it."
        case .apiNotEnabled:
            return "This key can't use the Gemini API. Enable the Generative Language API for its Google Cloud project."
        case .modelUnavailable(let model): return "This key can't use the model the app needs (\(model))."
        case .offline: return "Couldn't reach Google. Check your connection."
        case .failed(let status): return "Couldn't check the key right now (Google returned error \(status)). Try again later."
        }
    }
}

/// Checks a key with `GET /v1beta/models/{model}`. No retries; nothing is stored.
public struct GeminiKeyValidator: Sendable {
    public static let modelsURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/")!
    public static let timeout: Duration = .seconds(20)

    let client: GeminiClient

    /// Uses `client`'s session (so tests share its stub); the client's key closure is not used.
    public init(client: GeminiClient) {
        self.client = client
    }

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.client = GeminiClient(configuration: configuration, apiKey: { nil })
    }

    public func validate(key: String, model: String = GeminiModels.defaultReasoning) async -> KeyValidationResult {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .invalidKey }
        let name = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        var request = URLRequest(url: Self.modelsURL.appending(path: name))
        request.httpMethod = "GET"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = Self.timeout.seconds

        let session = client.session
        let body: Data
        let status: Int
        do {
            let (data, response) = try await client.send(timeout: Self.timeout, label: "key check") { [request] in
                try await session.data(for: request)
            }
            (body, status) = (data, response.statusCode)
        } catch {
            // Offline, timed out, TLS failures, cancelled: all "couldn't reach Google".
            return .offline
        }

        switch status {
        case 200..<300: return .valid
        case 429: return .rateLimited
        case 401: return .invalidKey
        case 400, 403:
            if GoogleErrorEnvelope.decode(body)?.rejectsKey == true { return .invalidKey }
            return status == 403 ? .apiNotEnabled : .invalidKey
        case 404: return .modelUnavailable(model: name)
        default: return .failed(status: status)
        }
    }
}
