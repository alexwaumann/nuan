import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini
import TranslateTestSupport

@Suite struct RequestShapeTests {
    private func reasoning(_ stub: Stub, models: GeminiModels = .defaults) -> GeminiReasoning {
        GeminiReasoning(client: stub.makeClient(), models: { models })
    }

    private func same(_ a: Any, _ b: Any) -> Bool {
        NSArray(array: [a]).isEqual(NSArray(array: [b]))
    }

    @Test func textRequestMatchesServer() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        _ = try await reasoning(stub).generateJSON(textRequest())

        let req = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(req.method == "POST")
        #expect(req.url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions")
        #expect(req.headers["x-goog-api-key"] == stub.key)
        #expect(req.headers["Content-Type"] ?? req.headers["content-type"] == "application/json")

        let expected: [String: Any] = [
            "model": "gemini-4-hydrogen",
            "system_instruction": "You are careful.",
            "input": [["type": "text", "text": "Hola"]],
            "response_format": [
                "type": "text", "mime_type": "application/json",
                "schema": try JSONSerialization.jsonObject(with: smallSchema),
            ],
            "store": false,
        ]
        #expect(same(try req.json(), expected))
        // Same key order as `{ ...body, store: false }` in gemini.ts.
        let text = String(decoding: req.body, as: UTF8.self)
        #expect(text.hasPrefix(#"{"model":"gemini-4-hydrogen","system_instruction":"#))
        #expect(text.hasSuffix(#","store":false}"#))
    }

    @Test(arguments: ["intent", "render", "back-translation", "drift"])
    func schemaIsEmbeddedVerbatim(name: String) async throws {
        let schema = try Data(contentsOf: Fixtures.parity("schemas/\(name)"))
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        _ = try await reasoning(stub).generateJSON(textRequest(schema: schema))
        let req = try #require(stub.requests.first)
        let marker = Data(#""schema":"#.utf8) + schema + Data("}".utf8)
        #expect(req.body.range(of: marker) != nil, "schema bytes must appear unchanged")
        let format = try #require(try req.json()["response_format"] as? [String: Any])
        #expect(same(format["schema"]!, try JSONSerialization.jsonObject(with: schema)))
    }

    @Test func smartUsesStrongerModelAndEffortSetsThinkingLevel() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let models = GeminiModels(reasoning: "r-model", reasoningSmart: "smart-model", tts: "t")
        let r = reasoning(stub, models: models)
        _ = try await r.generateJSON(textRequest(smart: true, effort: .high))
        _ = try await r.generateJSON(textRequest(smart: false, effort: .low))
        _ = try await r.generateJSON(textRequest(smart: false))

        let bodies = try stub.requests.map { try $0.json() }
        #expect(bodies[0]["model"] as? String == "smart-model")
        #expect(same(bodies[0]["generation_config"]!, ["thinking_level": "high"]))
        #expect(bodies[1]["model"] as? String == "r-model")
        #expect(same(bodies[1]["generation_config"]!, ["thinking_level": "low"]))
        #expect(bodies[2]["generation_config"] == nil)
    }

    @Test func modelsAreReadPerRequest() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let current = Locked(GeminiModels(reasoning: "first"))
        let r = GeminiReasoning(client: stub.makeClient(), models: { current.value })
        _ = try await r.generateJSON(textRequest())
        current.value = GeminiModels(reasoning: "second")
        _ = try await r.generateJSON(textRequest())
        #expect(try stub.requests.map { try $0.json()["model"] as? String } == ["first", "second"])
    }

    @Test func textPlusAudio() async throws {
        let audioURL = Fixtures.media("source.m4a")
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        _ = try await reasoning(stub).generateJSON(textRequest(audio: AudioInput(fileURL: audioURL, mimeType: "audio/mp4")))

        let body = try #require(stub.requests.first).json()
        let input = try #require(body["input"] as? [[String: Any]])
        #expect(input.count == 2)
        #expect(same(input[0], ["type": "text", "text": "Hola"]))
        #expect(input[1]["type"] as? String == "audio")
        #expect(input[1]["mime_type"] as? String == "audio/mp4")
        let encoded = try #require(input[1]["data"] as? String)
        let data = try #require(Data(base64Encoded: encoded))
        #expect(data == (try Data(contentsOf: audioURL)))
    }

    @Test func bodyIsUploadedFromAFileThatIsRemovedAfterwards() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        _ = try await reasoning(stub).generateJSON(textRequest())
        let req = try #require(stub.requests.first)
        #expect(!req.hadInMemoryBody)
        #expect(req.stagedFiles.count == 1)
        let (file, contents) = try #require(req.stagedFiles.first)
        #expect(file.lastPathComponent.hasPrefix("gemini-request-"))
        #expect(contents == req.body)
        #expect(stub.stagedFiles().isEmpty)
    }

    @Test func tempFileIsRemovedAfterFailure() async throws {
        let stub = Stub(replies: [Replies.googleError(400, "INVALID_ARGUMENT", "bad")])
        _ = await caughtError { _ = try await reasoning(stub).generateJSON(textRequest()) }
        #expect(stub.requests.count == 1)
        #expect(stub.stagedFiles().isEmpty)
    }

    @Test func largeAudioIsBase64EncodedInChunksCorrectly() async throws {
        // Not a multiple of 3 and several chunks long, so chunk boundaries and padding are exercised.
        let count = 5 * 1024 * 1024 + 2
        var bytes = Data(count: count)
        bytes.withUnsafeMutableBytes { raw in
            var x: UInt32 = 2_463_534_242
            for i in 0..<count {
                x ^= x << 13; x ^= x >> 17; x ^= x << 5
                raw[i] = UInt8(truncatingIfNeeded: x)
            }
        }
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let audioURL = stub.tempDir.deletingLastPathComponent().appending(path: "audio-\(UUID().uuidString).bin")
        try bytes.write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        _ = try await reasoning(stub).generateJSON(textRequest(audio: AudioInput(fileURL: audioURL, mimeType: "audio/ogg")))
        let input = try #require(try stub.requests.first?.json()["input"] as? [[String: Any]])
        let encoded = try #require(input[1]["data"] as? String)
        #expect(encoded == bytes.base64EncodedString())
    }

    @Test func speechRequestMatchesServer() async throws {
        let wav = WAV.wrapPCM16(Data(repeating: 1, count: 8), sampleRate: 24_000, channels: 1)
        let stub = Stub(replies: [Replies.audio(wav, mimeType: "audio/wav")])
        let speech = GeminiSpeech(client: stub.makeClient(), models: { GeminiModels(tts: "tts-model") })
        _ = try await speech.synthesize(SpeechRequest(text: "Hi <laugh>", style: "warm", voice: "Kore", lang: "en"))

        let expected: [String: Any] = [
            "model": "tts-model",
            "input": [[
                "type": "user_input",
                "content": [[
                    "type": "text", "text": "Hi <laugh>",
                    "annotations": [["type": "speech_metadata", "style": "warm"]],
                ]],
            ]],
            "response_format": ["type": "audio"],
            "generation_config": ["speech_config": [["voice": "Kore"]]],
            "store": false,
        ]
        #expect(same(try #require(stub.requests.first).json(), expected))
    }

    @Test func requestStringsAreEscapedAsJSON() async throws {
        let tricky = "quote \" backslash \\ newline \n tab \t control \u{01} emoji 🙂 slash / ไทย"
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        _ = try await reasoning(stub).generateJSON(textRequest(prompt: tricky))
        let input = try #require(try stub.requests.first?.json()["input"] as? [[String: Any]])
        #expect(input[0]["text"] as? String == tricky)
    }
}

final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
