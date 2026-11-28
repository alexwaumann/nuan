import Foundation

/// The parts of an Interactions API response the app reads (InteractionResponse in gemini.ts).
public struct InteractionResponse: Sendable, Decodable, Equatable {
    public struct Content: Sendable, Decodable, Equatable {
        public var type: String
        public var text: String?
        public var data: String?
        public var mimeType: String?

        enum CodingKeys: String, CodingKey {
            case type, text, data
            case mimeType = "mime_type"
        }
    }

    public struct Step: Sendable, Decodable, Equatable {
        public var type: String
        public var content: [Content]?
    }

    public struct ErrorDetail: Sendable, Decodable, Equatable {
        public var code: String?
        public var message: String?
    }

    public var status: String?
    public var steps: [Step]?
    public var errors: [ErrorDetail]?

    /// Concatenated text of the model_output steps (`outputText`).
    public var outputText: String {
        var parts = ""
        for step in steps ?? [] where step.type == "model_output" {
            for c in step.content ?? [] where c.type == "text" {
                if let text = c.text, !text.isEmpty { parts += text }
            }
        }
        return parts
    }

    /// The first audio part of any step (`outputAudio`): base64 data and its mime type.
    public var outputAudio: (data: String, mimeType: String)? {
        for step in steps ?? [] {
            for c in step.content ?? [] where c.type == "audio" {
                if let data = c.data, !data.isEmpty { return (data, c.mimeType ?? "audio/wav") }
            }
        }
        return nil
    }
}

/// Google's JSON error envelope: `{ "error": { "code", "message", "status", "details": [...] } }`.
struct GoogleErrorEnvelope: Decodable {
    struct Detail: Decodable {
        var reason: String?
    }

    struct Body: Decodable {
        var message: String?
        var status: String?
        var details: [Detail]?
    }

    var error: Body?

    static func decode(_ data: Data) -> Body? {
        let decoder = JSONDecoder()
        if let one = try? decoder.decode(GoogleErrorEnvelope.self, from: data) { return one.error }
        // The Interactions endpoint has been seen wrapping the envelope in an array.
        return (try? decoder.decode([GoogleErrorEnvelope].self, from: data))?.compactMap(\.error).first
    }
}

extension GoogleErrorEnvelope.Body {
    /// True when Google refused the key itself (invalid, expired, revoked, leaked), as opposed to
    /// the key being fine but lacking access to the API or model.
    var rejectsKey: Bool {
        if details?.contains(where: { $0.reason?.hasPrefix("API_KEY_") == true }) == true { return true }
        let text = (message ?? "").lowercased()
        return text.contains("api key not valid") || text.contains("api key expired")
            || text.contains("api key not found") || text.contains("api key was reported as leaked")
    }
}
