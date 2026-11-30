import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini

@Suite struct UsageTests {
    static var usage: [String: Any] { [
        "total_input_tokens": 1200,
        "input_tokens_by_modality": [["modality": "text", "tokens": 200], ["modality": "audio", "tokens": 1000]],
        "total_output_tokens": 300,
        "output_tokens_by_modality": [["modality": "text", "tokens": 300]],
        "total_thought_tokens": 150,
        "total_tokens": 1650,
    ] }

    static func textWithUsage(_ text: String) -> StubReply {
        .json(200, [
            "status": "completed",
            "steps": [["type": "model_output", "content": [["type": "text", "text": text]]]],
            "usage": usage,
        ])
    }

    @Test func parsesTheUsageObject() throws {
        let data = try JSONSerialization.data(withJSONObject: ["status": "completed", "usage": Self.usage])
        let u = try #require(try JSONDecoder().decode(InteractionResponse.self, from: data).usage)
        #expect(u.totalInputTokens == 1200)
        #expect(u.inputAudioTokens == 1000)
        #expect(u.inputTextTokens == 200)
        #expect(u.outputTextTokens == 300)
        #expect(u.outputAudioTokens == 0)
        #expect(u.thoughtTokens == 150)
        #expect(u.totalTokens == 1650)
    }

    @Test func anUnreadableUsageIsIgnored() throws {
        let data = Data(#"{"status":"completed","usage":"nope"}"#.utf8)
        let r = try JSONDecoder().decode(InteractionResponse.self, from: data)
        #expect(r.status == "completed")
        #expect(r.usage == nil)
    }

    @Test func reasoningRecordsOneCallWithTokensModelAndThinkingLevel() async throws {
        let stub = Stub(replies: [.error(.timedOut), Self.textWithUsage(#"{"ok":true}"#)])
        let recorder = UsageRecorder()
        try await ProviderUsage.$recorder.withValue(recorder) {
            _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest("render", effort: .low))
        }
        let call = try #require(recorder.calls.first)
        #expect(recorder.calls.count == 1)
        #expect(call.provider == "gemini")
        #expect(call.label == "render")
        #expect(call.model == GeminiModels.defaultReasoning)
        #expect(call.thinkingLevel == "low")
        #expect(call.inputTextTokens == 200)
        #expect(call.inputAudioTokens == 1000)
        #expect(call.outputTextTokens == 300)
        #expect(call.thoughtTokens == 150)
        #expect(call.totalTokens == 1650)
        #expect(call.audioSeconds == 40)
        #expect(call.attempts == 2)
        #expect(call.outcome == .success)
        #expect(call.errorCode == nil)
    }

    @Test func aFailedCallIsRecordedWithItsCode() async throws {
        let stub = Stub(replies: [Replies.googleError(400, "INVALID_ARGUMENT", "bad")])
        let recorder = UsageRecorder()
        await ProviderUsage.$recorder.withValue(recorder) {
            _ = try? await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest("understand", smart: true))
        }
        let call = try #require(recorder.calls.first)
        #expect(call.model == GeminiModels.defaultReasoningSmart)
        #expect(call.outcome == .failure)
        #expect(call.errorCode == "http_400")
        #expect(call.attempts == 1)
    }

    @Test func invalidJSONStillRecordsTheTokensSpent() async throws {
        let stub = Stub(replies: [Self.textWithUsage("not json")])
        let recorder = UsageRecorder()
        await ProviderUsage.$recorder.withValue(recorder) {
            _ = try? await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest())
        }
        let call = try #require(recorder.calls.first)
        #expect(call.errorCode == "invalid_json")
        #expect(call.outputTextTokens == 300)
    }

    @Test func speechRecordsAudioTokensAndSeconds() async throws {
        let pcm = Data(count: 48_000)  // 1 s of 16-bit mono 24 kHz
        let stub = Stub(replies: [
            .json(200, [
                "status": "completed",
                "steps": [["type": "model_output", "content": [["type": "audio", "data": pcm.base64EncodedString(), "mime_type": "audio/L16;rate=24000"]]]],
                "usage": [
                    "total_input_tokens": 20, "input_tokens_by_modality": [["modality": "text", "tokens": 20]],
                    "total_output_tokens": 25, "output_tokens_by_modality": [["modality": "audio", "tokens": 25]],
                    "total_tokens": 45,
                ],
            ])
        ])
        let recorder = UsageRecorder()
        try await ProviderUsage.$recorder.withValue(recorder) {
            _ = try await GeminiSpeech(client: stub.makeClient())
                .synthesize(SpeechRequest(text: "hi", style: "calm", voice: "Kore", lang: "en"))
        }
        let call = try #require(recorder.calls.first)
        #expect(call.label == "speech")
        #expect(call.model == GeminiModels.defaultTTS)
        #expect(call.inputTextTokens == 20)
        #expect(call.outputAudioTokens == 25)
        #expect(call.audioSeconds == 1)
        #expect(call.thinkingLevel == nil)
    }

    @Test func nothingIsRecordedWithoutARecorder() async throws {
        let stub = Stub(replies: [Self.textWithUsage(#"{"ok":true}"#)])
        _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest())
        #expect(ProviderUsage.recorder == nil)
    }

    @Test func memoryStagingWritesNoFileAndSendsInlineAudio() async throws {
        let stub = Stub(replies: [Self.textWithUsage(#"{"ok":true}"#)])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let key = stub.key
        let client = GeminiClient(configuration: config, temporaryDirectory: stub.tempDir, staging: .memory, apiKey: { key })
        let audio = Data((0..<3000).map { UInt8($0 % 251) })
        _ = try await GeminiReasoning(client: client)
            .generateJSON(textRequest(audio: AudioInput(data: audio, mimeType: "audio/mp4")))
        let r = try #require(stub.requests.first)
        #expect(r.stagedFiles.isEmpty, "nothing is staged on disk")
        let input = try #require(try r.json()["input"] as? [[String: Any]])
        #expect(input.last?["data"] as? String == audio.base64EncodedString())
        #expect(input.last?["mime_type"] as? String == "audio/mp4")
        #expect(try r.json()["store"] as? Bool == false)
    }

    @Test func wavDurationFromTheHeader() {
        let wav = WAV.wrapPCM16(Data(count: 96_000), sampleRate: 24_000, channels: 1)
        #expect(WAV.durationSeconds(wav) == 2)
        #expect(WAV.durationSeconds(Data("nope".utf8)) == nil)
    }
}
