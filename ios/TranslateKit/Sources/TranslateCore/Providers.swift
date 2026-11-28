import Foundation

// Provider seams (port of server/src/providers/types.ts). The pipeline only talks to these
// protocols; TranslateGemini holds the reasoning implementation and Gemini speech, TranslateElevenLabs
// the optional ElevenLabs speech. This file is a frozen interface
// shared by several work packages: do not change signatures without coordinating.

public struct AudioInput: Sendable, Equatable {
    /// A compact audio file on disk. Read in chunks; never loaded whole by the client.
    public var fileURL: URL
    public var mimeType: String

    public init(fileURL: URL, mimeType: String) {
        self.fileURL = fileURL
        self.mimeType = mimeType
    }
}

public enum ReasoningEffort: String, Sendable, Codable {
    case low, medium, high
}

public struct StructuredRequest: Sendable {
    /// Stable instructions (role, rules, safety).
    public var system: String
    /// Per-call content (context + the material to analyze).
    public var prompt: String
    public var audio: AudioInput?
    /// The output JSON Schema as UTF-8 JSON text, embedded verbatim in the request.
    public var schemaJSON: Data
    /// Use the stronger model.
    public var smart: Bool
    /// Hint for how much the model should deliberate.
    public var effort: ReasoningEffort?
    /// Short label for errors, e.g. "understand", "render".
    public var label: String

    public init(
        system: String,
        prompt: String,
        audio: AudioInput? = nil,
        schemaJSON: Data,
        smart: Bool = false,
        effort: ReasoningEffort? = nil,
        label: String
    ) {
        self.system = system
        self.prompt = prompt
        self.audio = audio
        self.schemaJSON = schemaJSON
        self.smart = smart
        self.effort = effort
        self.label = label
    }
}

public protocol ReasoningProvider: Sendable {
    var id: String { get }
    /// Returns the model's JSON object as UTF-8 JSON text (unvalidated; callers decode and validate).
    /// Throws `ProviderError` with a message containing "invalid JSON" or "no text" when the
    /// output is not a JSON object, as the server does.
    func generateJSON(_ request: StructuredRequest) async throws -> Data
}

public struct SpeechRequest: Sendable, Equatable {
    /// Text read verbatim, may contain inline tags like <laugh>.
    public var text: String
    /// Delivery instruction (never read aloud).
    public var style: String
    public var voice: String
    public var lang: String
    /// The tone and formality the text was written in, for providers that steer delivery with their
    /// own tags instead of `style` (ElevenLabs). Nil for voice samples.
    public var tone: ToneID?
    public var register: Register?

    public init(text: String, style: String, voice: String, lang: String, tone: ToneID? = nil, register: Register? = nil) {
        self.text = text
        self.style = style
        self.voice = voice
        self.lang = lang
        self.tone = tone
        self.register = register
    }
}

public protocol SpeechProvider: Sendable {
    var id: String { get }
    /// Returns a complete WAV file (raw PCM from the model is wrapped in a WAV header).
    func synthesize(_ request: SpeechRequest) async throws -> Data
}

public struct ProviderError: Error, LocalizedError, Sendable, Equatable {
    public var message: String
    public var retryable: Bool

    public init(_ message: String, retryable: Bool = false) {
        self.message = message
        self.retryable = retryable
    }

    public var errorDescription: String? { message }
}

/// Media failures with user-facing wording (port of MediaError in server/src/media/ffmpeg.ts).
public struct MediaError: Error, LocalizedError, Sendable, Equatable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
