import Foundation
import TranslateCore

/// Supplies the model id per request, so a change in Settings > Advanced > Models applies at once.
public typealias ElevenLabsModelProvider = @Sendable () async -> String

/// Text to speech with ElevenLabs: `POST /v1/text-to-speech/{voice_id}?output_format=wav_24000`.
/// `request.voice` is the ElevenLabs voice id; `request.style` is ignored (delivery comes from
/// `request.tone` and `request.register`, see `ElevenLabsDelivery`). Returns the WAV file as sent
/// (RIFF, 16-bit mono 24 kHz).
public struct ElevenLabsSpeech: SpeechProvider {
    public static let defaultModel = "eleven_v4"
    public static let outputFormat = "wav_24000"
    public static let timeout: Duration = .seconds(120)

    public let id = "elevenlabs"
    let client: ElevenLabsClient
    let model: ElevenLabsModelProvider

    public init(client: ElevenLabsClient, model: @escaping ElevenLabsModelProvider = { ElevenLabsSpeech.defaultModel }) {
        self.client = client
        self.model = model
    }

    public func synthesize(_ request: SpeechRequest) async throws -> Data {
        guard ElevenLabsVoiceID.isValid(request.voice) else { throw ProviderError(ElevenLabsMessages.missingVoice) }
        let modelId = await Self.modelId(model())
        let (data, _) = try await client.request(
            "POST", path: "v1/text-to-speech/\(request.voice)",
            query: [URLQueryItem(name: "output_format", value: Self.outputFormat)],
            json: try Self.body(for: request, model: modelId), accept: "audio/wav",
            timeout: Self.timeout, label: "speech", context: ErrorContext(model: modelId, voiceCall: true))
        guard data.count > 44, data.starts(with: Data("RIFF".utf8)) else {
            throw ProviderError(ElevenLabsMessages.unexpectedAudio)
        }
        return data
    }

    /// A blank override means the default.
    static func modelId(_ value: String) -> String {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? defaultModel : t
    }

    /// The base language code ("th-TH" -> "th").
    static func languageCode(_ lang: String) -> String? {
        let base = lang.split(separator: "-").first.map { $0.lowercased() } ?? ""
        return base.isEmpty ? nil : base
    }

    struct Body: Encodable {
        struct VoiceSettings: Encodable {
            var stability: Double
            var similarity_boost: Double
        }
        var text: String
        var model_id: String
        var language_code: String?
        var voice_settings: VoiceSettings
    }

    static func body(for request: SpeechRequest, model: String) throws -> Data {
        let body = Body(
            text: ElevenLabsDelivery.script(request.text, tone: request.tone, register: request.register),
            model_id: model, language_code: languageCode(request.lang),
            voice_settings: Body.VoiceSettings(
                stability: ElevenLabsDelivery.stability(tone: request.tone, register: request.register, model: model),
                similarity_boost: ElevenLabsDelivery.similarityBoost))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(body)
    }
}
