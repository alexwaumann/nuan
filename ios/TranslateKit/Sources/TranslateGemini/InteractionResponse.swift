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

    /// Token counts (`usage`). Every field is optional and an unreadable `usage` is ignored, so a
    /// change in its shape never fails a call.
    public struct Usage: Sendable, Decodable, Equatable {
        public struct ModalityTokens: Sendable, Decodable, Equatable {
            /// "text", "audio", "image", ...
            public var modality: String?
            public var tokens: Int?
        }

        public var totalInputTokens: Int?
        public var inputTokensByModality: [ModalityTokens]?
        public var totalOutputTokens: Int?
        public var outputTokensByModality: [ModalityTokens]?
        public var totalThoughtTokens: Int?
        public var totalTokens: Int?

        enum CodingKeys: String, CodingKey {
            case totalInputTokens = "total_input_tokens"
            case inputTokensByModality = "input_tokens_by_modality"
            case totalOutputTokens = "total_output_tokens"
            case outputTokensByModality = "output_tokens_by_modality"
            case totalThoughtTokens = "total_thought_tokens"
            case totalTokens = "total_tokens"
        }

        public init(
            totalInputTokens: Int? = nil, inputTokensByModality: [ModalityTokens]? = nil, totalOutputTokens: Int? = nil,
            outputTokensByModality: [ModalityTokens]? = nil, totalThoughtTokens: Int? = nil, totalTokens: Int? = nil
        ) {
            self.totalInputTokens = totalInputTokens
            self.inputTokensByModality = inputTokensByModality
            self.totalOutputTokens = totalOutputTokens
            self.outputTokensByModality = outputTokensByModality
            self.totalThoughtTokens = totalThoughtTokens
            self.totalTokens = totalTokens
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            totalInputTokens = try? c.decodeIfPresent(Int.self, forKey: .totalInputTokens)
            inputTokensByModality = try? c.decodeIfPresent([ModalityTokens].self, forKey: .inputTokensByModality)
            totalOutputTokens = try? c.decodeIfPresent(Int.self, forKey: .totalOutputTokens)
            outputTokensByModality = try? c.decodeIfPresent([ModalityTokens].self, forKey: .outputTokensByModality)
            totalThoughtTokens = try? c.decodeIfPresent(Int.self, forKey: .totalThoughtTokens)
            totalTokens = try? c.decodeIfPresent(Int.self, forKey: .totalTokens)
        }

        static func tokens(_ list: [ModalityTokens]?, _ modality: String) -> Int {
            (list ?? []).filter { $0.modality?.lowercased() == modality }.reduce(0) { $0 + max(0, $1.tokens ?? 0) }
        }

        /// Audio input tokens.
        public var inputAudioTokens: Int { Self.tokens(inputTokensByModality, "audio") }
        /// Input tokens that are not audio (text, and anything else billed like text).
        public var inputTextTokens: Int { max(0, (totalInputTokens ?? 0) - inputAudioTokens) }
        public var outputAudioTokens: Int { Self.tokens(outputTokensByModality, "audio") }
        /// Output tokens that are not audio. Thought tokens are counted separately.
        public var outputTextTokens: Int { max(0, (totalOutputTokens ?? 0) - outputAudioTokens) }
        public var thoughtTokens: Int { max(0, totalThoughtTokens ?? 0) }
    }

    public var status: String?
    public var steps: [Step]?
    public var errors: [ErrorDetail]?
    public var usage: Usage?

    enum CodingKeys: String, CodingKey {
        case status, steps, errors, usage
    }

    public init(status: String? = nil, steps: [Step]? = nil, errors: [ErrorDetail]? = nil, usage: Usage? = nil) {
        self.status = status
        self.steps = steps
        self.errors = errors
        self.usage = usage
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        steps = try c.decodeIfPresent([Step].self, forKey: .steps)
        errors = try c.decodeIfPresent([ErrorDetail].self, forKey: .errors)
        usage = try? c.decodeIfPresent(Usage.self, forKey: .usage)
    }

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
