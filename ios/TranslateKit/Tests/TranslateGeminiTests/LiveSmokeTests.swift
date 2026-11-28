import Foundation
import Testing
import TranslateCore
import TranslateGemini

private let liveGeminiKey: String? = {
    let env = ProcessInfo.processInfo.environment
    return (env["NUAN_LIVE_GEMINI_KEY"] ?? env["TEST_RUNNER_NUAN_LIVE_GEMINI_KEY"]).flatMap { $0.isEmpty ? nil : $0 }
}()

/// Opt-in check against the real API. Runs only when `NUAN_LIVE_GEMINI_KEY` is set
/// (for xcodebuild, export `TEST_RUNNER_NUAN_LIVE_GEMINI_KEY`). Optional overrides:
/// `NUAN_LIVE_MODEL_REASONING`, `NUAN_LIVE_MODEL_TTS`.
@Suite(.enabled(if: liveGeminiKey != nil, "set NUAN_LIVE_GEMINI_KEY to run"))
struct LiveSmokeTests {

    static var models: GeminiModels {
        let env = ProcessInfo.processInfo.environment
        var m = GeminiModels.defaults
        if let r = env["NUAN_LIVE_MODEL_REASONING"], !r.isEmpty { m.reasoning = r; m.reasoningSmart = r }
        if let t = env["NUAN_LIVE_MODEL_TTS"], !t.isEmpty { m.tts = t }
        return m
    }

    @Test func liveRoundTrip() async throws {
        let key = try #require(liveGeminiKey)
        let models = Self.models
        #expect(await GeminiKeyValidator().validate(key: key, model: models.reasoning) == .valid)

        let client = GeminiClient(apiKey: { key })
        let schema = Data(#"{"type":"object","properties":{"greeting":{"type":"string"}},"required":["greeting"]}"#.utf8)
        let json = try await GeminiReasoning(client: client, models: { models }).generateJSON(StructuredRequest(
            system: "Reply with JSON only.", prompt: "Say hello in Spanish.", schemaJSON: schema, effort: .low, label: "live"))
        let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(object["greeting"] is String)

        let wav = try await GeminiSpeech(client: client, models: { models })
            .synthesize(SpeechRequest(text: "Hola", style: "Say cheerfully", voice: "Kore", lang: "es"))
        #expect(wav.starts(with: Data("RIFF".utf8)))
        #expect(wav.count > 44)
    }
}
