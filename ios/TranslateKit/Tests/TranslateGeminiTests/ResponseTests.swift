import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini

@Suite struct ReasoningResponseTests {
    private func generate(_ reply: StubReply, label: String = "render") async throws -> (Data, Stub) {
        let stub = Stub(replies: [reply])
        let data = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest(label))
        return (data, stub)
    }

    @Test(arguments: [
        #"{"ok":true}"#,
        "```json\n{\"ok\":true}\n```",
        "  ```JSON {\"ok\":true}```  ",
        "```\n{\"ok\":true}\n```",
    ])
    func returnsTheJSONObjectText(text: String) async throws {
        let (data, _) = try await generate(Replies.text(text))
        #expect(String(decoding: data, as: UTF8.self) == #"{"ok":true}"#)
    }

    @Test func joinsModelOutputTextPartsOnly() async throws {
        let reply = StubReply.json(200, [
            "status": "completed",
            "steps": [
                ["type": "thought", "content": [["type": "text", "text": "nope"]]],
                ["type": "model_output", "content": [["type": "text", "text": #"{"a":"#], ["type": "text", "text": "1}"]]],
            ],
        ])
        let (data, _) = try await generate(reply)
        #expect(String(decoding: data, as: UTF8.self) == #"{"a":1}"#)
    }

    @Test func noTextIsRetryableAndNotRetriedByTheClient() async throws {
        let stub = Stub(replies: [.json(200, ["status": "completed", "steps": []])])
        await expectProviderError("Model returned no text (render)", retryable: true) {
            _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest("render"))
        }
        #expect(stub.requests.count == 1)
    }

    @Test(arguments: ["not json", "[1,2]", "\"string\"", #"{"ok":tru"#])
    func invalidJSONIsRetryable(text: String) async throws {
        let stub = Stub(replies: [Replies.text(text)])
        await expectProviderError("Model returned invalid JSON (render)", retryable: true) {
            _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest("render"))
        }
        #expect(stub.requests.count == 1)
    }

    @Test func unreadable200IsRetried() async throws {
        let stub = Stub(replies: [.http(200, body: Data("<html>".utf8)), Replies.text(#"{"ok":true}"#)])
        _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest())
        #expect(stub.requests.count == 2)
    }

    @Test func invalidSchemaIsRejectedBeforeSending() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        await expectProviderError("Invalid response schema (render)") {
            _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest("render", schema: Data("{".utf8)))
        }
        #expect(stub.requests.isEmpty)
    }
}

@Suite struct SpeechResponseTests {
    private let request = SpeechRequest(text: "Hello", style: "calm", voice: "Kore", lang: "en")

    private func synthesize(_ reply: StubReply) async throws -> Data {
        let stub = Stub(replies: [reply])
        return try await GeminiSpeech(client: stub.makeClient()).synthesize(request)
    }

    @Test func wavIsPassedThrough() async throws {
        let wav = WAV.wrapPCM16(Data([1, 0, 2, 0, 3, 0]), sampleRate: 16_000, channels: 1)
        #expect(try await synthesize(Replies.audio(wav, mimeType: "audio/wav")) == wav)
        #expect(try await synthesize(Replies.audio(wav, mimeType: nil)) == wav)
        // Even when mislabelled, a RIFF file is returned as is.
        #expect(try await synthesize(Replies.audio(wav, mimeType: "audio/L16;rate=24000")) == wav)
    }

    @Test func pcmIsWrappedInAWavHeader() async throws {
        let pcm = Data((0..<4800).map { UInt8(truncatingIfNeeded: $0) })
        let out = try await synthesize(Replies.audio(pcm, mimeType: "audio/L16;codec=pcm;rate=24000"))
        let header = try WAVHeader(out)
        #expect(header.riff == "RIFF" && header.wave == "WAVE" && header.fmt == "fmt " && header.dataTag == "data")
        #expect(header.riffSize == UInt32(36 + pcm.count))
        #expect(header.format == 1)
        #expect(header.channels == 1)
        #expect(header.sampleRate == 24_000)
        #expect(header.byteRate == 48_000)
        #expect(header.blockAlign == 2)
        #expect(header.bitsPerSample == 16)
        #expect(header.dataSize == UInt32(pcm.count))
        #expect(out.count == 44 + pcm.count)
        #expect(out.suffix(pcm.count) == pcm)
    }

    @Test func pcmRateAndChannelsComeFromTheMimeType() throws {
        let pcm = Data(repeating: 7, count: 4003)  // trailing partial frame is dropped
        let out = try WAV.normalize(pcm, mimeType: "audio/pcm; rate=16000; channels=2")
        let header = try WAVHeader(out)
        #expect(header.sampleRate == 16_000)
        #expect(header.channels == 2)
        #expect(header.byteRate == 64_000)
        #expect(header.blockAlign == 4)
        #expect(header.dataSize == 4000)
        #expect(out.count == 44 + 4000)
    }

    @Test func pcmWithoutRateDefaultsTo24kMono() throws {
        let header = try WAVHeader(WAV.normalize(Data(count: 10), mimeType: "audio/L16"))
        #expect(header.sampleRate == 24_000 && header.channels == 1)
    }

    @Test func unsupportedFormatIsAnError() async throws {
        await expectProviderError("Speech model returned audio in an unsupported format (audio/mpeg)") {
            _ = try await synthesize(Replies.audio(Data([0xFF, 0xFB, 0x90]), mimeType: "audio/mpeg"))
        }
    }

    @Test func noAudioIsAnError() async throws {
        await expectProviderError("Speech model returned no audio", retryable: false) {
            _ = try await synthesize(Replies.text("I can't"))
        }
    }

    @Test func speechTimeoutLabel() async throws {
        let stub = Stub(replies: [.error(.timedOut)])
        await expectProviderError("speech timed out", retryable: true) {
            _ = try await GeminiSpeech(client: stub.makeClient(retryDelays: [])).synthesize(request)
        }
    }
}

/// Parses the canonical 44-byte header written by `WAV.wrapPCM16`.
struct WAVHeader {
    var riff, wave, fmt, dataTag: String
    var riffSize, fmtSize, sampleRate, byteRate, dataSize: UInt32
    var format, channels, blockAlign, bitsPerSample: UInt16

    init(_ data: Data) throws {
        let d = [UInt8](data)
        try #require(d.count >= 44)
        func str(_ o: Int) -> String { String(decoding: d[o..<o + 4], as: UTF8.self) }
        func u32(_ o: Int) -> UInt32 { UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24 }
        func u16(_ o: Int) -> UInt16 { UInt16(d[o]) | UInt16(d[o + 1]) << 8 }
        riff = str(0); riffSize = u32(4); wave = str(8); fmt = str(12); fmtSize = u32(16)
        format = u16(20); channels = u16(22); sampleRate = u32(24); byteRate = u32(28)
        blockAlign = u16(32); bitsPerSample = u16(34); dataTag = str(36); dataSize = u32(40)
    }
}

@Suite struct GoogleErrorEnvelopeTests {
    private let object = #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}"#

    @Test func decodesObjectForm() {
        #expect(GoogleErrorEnvelope.decode(Data(object.utf8))?.rejectsKey == true)
    }

    @Test func decodesArrayWrappedForm() {
        #expect(GoogleErrorEnvelope.decode(Data("[\(object)]".utf8))?.rejectsKey == true)
    }
}
