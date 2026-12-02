import Foundation
import Testing
import TranslateCore
@testable import TranslateElevenLabs

@Suite struct StreamingSpeechTests {
    func speech(_ stub: Stub, history: ElevenLabsSpeech.HistoryPolicy = .keep, cleanups: CleanupLog? = nil) -> ElevenLabsStreamingSpeech {
        var onCleanup: (@Sendable (ElevenLabsSpeech.HistoryCleanup) -> Void)?
        if let cleanups { onCleanup = { cleanups.add($0) } }
        return ElevenLabsStreamingSpeech(
            client: stub.makeClient(), model: { "eleven_v4_turbo" }, history: history, onHistoryCleanup: onCleanup)
    }

    func collect(_ stream: SpeechStream) async throws -> [Data] {
        var out: [Data] = []
        for try await c in stream.chunks { out.append(c) }
        return out
    }

    @Test func streamsPCMInWholeSamplesFromTheTurboModel() async throws {
        // Pieces of odd length: samples must never be split.
        let pieces = [Data([1, 2, 3]), Data([4, 5, 6, 7, 8]), Data([9]), Data([10, 11, 12])]
        let stub = Stub(replies: [.chunks(headers: ["character-cost": "17"], pieces)])
        let recorder = UsageRecorder()
        let stream = try await ProviderUsage.$recorder.withValue(recorder) {
            try await speech(stub).stream(speechRequest(text: "สวัสดี <laugh> นะ [whispers] ครับ"))
        }
        #expect(stream.sampleRate == 24_000)
        let chunks = try await collect(stream)
        #expect(chunks.allSatisfy { $0.count % 2 == 0 })
        #expect(chunks.reduce(Data(), +) == Data(1...12))

        let request = try #require(stub.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.path == "/v1/text-to-speech/CwhRBWXzGAHq8TQ4Fs17/stream")
        #expect(request.query("output_format") == "pcm_24000")
        #expect(request.query("enable_logging") == nil)
        let json = try request.json()
        #expect(json["model_id"] as? String == "eleven_v4_turbo")
        #expect(json["text"] as? String == "สวัสดี นะ ครับ", "no tags at all for the turbo model")
        #expect(json["language_code"] as? String == "th")

        // Usage once the stream ended: billed characters, audio seconds, success.
        #expect(recorder.calls.count == 1)
        let usage = try #require(recorder.calls.first)
        #expect(usage.provider == "elevenlabs" && usage.label == "speech" && usage.model == "eleven_v4_turbo")
        #expect(usage.characters == 17)
        #expect(usage.outcome == .success && usage.attempts == 1)
        #expect(abs((usage.audioSeconds ?? 0) - 12.0 / 48_000) < 1e-9)
    }

    @Test func theGenerationIsDeletedFromTheHistoryAfterTheStream() async throws {
        let stub = Stub(replies: [
            .chunks(headers: ["history-item-id": "hist_123"], [Data(count: 480)]),
            .http(200, body: Data("{}".utf8)),
        ])
        let cleanups = CleanupLog()
        let chunks = try await collect(try await speech(stub, history: .deleteAfterSynthesis, cleanups: cleanups).stream(speechRequest()))
        #expect(chunks.reduce(0) { $0 + $1.count } == 480)
        #expect(stub.requests.count == 2)
        #expect(stub.requests[1].method == "DELETE")
        #expect(stub.requests[1].url.path == "/v1/history/hist_123")
        #expect(cleanups.all == [.deleted])
    }

    @Test func zeroRetentionAsksForNoLogging() async throws {
        let stub = Stub(replies: [.chunks(headers: [:], [Data(count: 4)])])
        _ = try await collect(try await speech(stub, history: .zeroRetention).stream(speechRequest()))
        #expect(stub.requests.first?.query("enable_logging") == "false")
    }

    @Test func aRefusalThrowsBeforeAnyAudio() async throws {
        let stub = Stub(replies: [.detail(401, "invalid_api_key", "Invalid API key")])
        let recorder = UsageRecorder()
        let error = await caughtError {
            _ = try await ProviderUsage.$recorder.withValue(recorder) { try await speech(stub).stream(speechRequest()) }
        }
        #expect(error?.message == ElevenLabsMessages.rejectedKey)
        #expect(stub.requests.count == 1, "not retried")
        #expect(recorder.calls.first?.outcome == .failure)
        #expect(recorder.calls.first?.errorCode == "http_401")
    }

    @Test func aBusyAnswerIsRetriedOnceBeforeAudio() async throws {
        let stub = Stub(replies: [
            .detail(429, "too_many_concurrent_requests", "busy", headers: ["Retry-After": "0"]),
            .chunks(headers: [:], [Data(count: 8)]),
        ])
        let chunks = try await collect(try await speech(stub).stream(speechRequest()))
        #expect(chunks.reduce(0) { $0 + $1.count } == 8)
        #expect(stub.requests.count == 2)
    }

    @Test func noAudioAtAllEndsTheStreamWithAnError() async throws {
        let stub = Stub(replies: [.chunks(headers: [:], [])])
        let stream = try await speech(stub).stream(speechRequest())
        await #expect(throws: ProviderError.self) { _ = try await collect(stream) }
    }

    @Test func plainTextDropsEveryTag() {
        #expect(ElevenLabsDelivery.plainText("Hi <laugh> there [excited] friend <foo>!") == "Hi there friend!")
        #expect(ElevenLabsDelivery.plainText("[warm voice]") == "")
    }
}
