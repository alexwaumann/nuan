import Foundation
import Synchronization
import Testing
import TranslateCore
@testable import TranslateElevenLabs

@Suite struct UsageAndHistoryTests {
    private func request() -> SpeechRequest {
        SpeechRequest(text: "สวัสดี", style: "x", voice: "CwhRBWXzGAHq8TQ4Fs17", lang: "th", tone: .warm, register: .casual)
    }

    @Test func recordsCharactersFromTheHeaderAndTheAudioLength() async throws {
        let stub = Stub(replies: [.wav(sampleWAV(frames: 24_000))])
        let recorder = UsageRecorder()
        try await ProviderUsage.$recorder.withValue(recorder) {
            _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(request())
        }
        let call = try #require(recorder.calls.first)
        #expect(call.provider == "elevenlabs")
        #expect(call.model == "eleven_v4")
        #expect(call.characters == 33)
        #expect(call.audioSeconds == 1)
        #expect(call.outcome == .success)
        #expect(call.attempts == 1)
    }

    @Test func withoutTheHeaderCharactersAreCountedFromTheTextSent() async throws {
        let stub = Stub(replies: [.http(200, headers: ["content-type": "audio/wav"], body: sampleWAV())])
        let recorder = UsageRecorder()
        try await ProviderUsage.$recorder.withValue(recorder) {
            _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(request())
        }
        let sent = try #require(try stub.requests.first?.json()["text"] as? String)
        #expect(recorder.calls.first?.characters == sent.unicodeScalars.count)
    }

    @Test func keepIsTheDefaultAndSendsNoLoggingFlag() async throws {
        let stub = Stub(replies: [.wav()])
        _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(request())
        #expect(stub.requests.first?.query("enable_logging") == nil)
        #expect(stub.requests.count == 1)
    }

    @Test func zeroRetentionSendsEnableLoggingFalse() async throws {
        let stub = Stub(replies: [.wav()])
        _ = try await ElevenLabsSpeech(client: stub.makeClient(), history: .zeroRetention).synthesize(request())
        #expect(stub.requests.first?.query("enable_logging") == "false")
        #expect(stub.requests.count == 1)
    }

    @Test func deleteAfterSynthesisDeletesTheHistoryItem() async throws {
        let stub = Stub(replies: [
            .http(200, headers: ["content-type": "audio/wav", "history-item-id": "abc123XYZ"], body: sampleWAV()),
            .json(200, ["status": "ok"]),
        ])
        let outcomes = Mutex<[ElevenLabsSpeech.HistoryCleanup]>([])
        let speech = ElevenLabsSpeech(
            client: stub.makeClient(), history: .deleteAfterSynthesis,
            onHistoryCleanup: { o in outcomes.withLock { $0.append(o) } })
        _ = try await speech.synthesize(request())
        #expect(stub.requests.count == 2)
        let delete = try #require(stub.requests.last)
        #expect(delete.method == "DELETE")
        #expect(delete.url.path() == "/v1/history/abc123XYZ")
        #expect(outcomes.withLock { $0 } == [.deleted])
    }

    /// ElevenLabs sometimes has not saved the item yet when the delete arrives.
    @Test func deleteIsTriedAgainWhenTheItemIsNotFoundYet() async throws {
        let stub = Stub(replies: [
            .http(200, headers: ["content-type": "audio/wav", "history-item-id": "abc123XYZ"], body: sampleWAV()),
            .json(404, ["detail": ["code": "history_item_not_found"]]),
            .json(404, ["detail": ["code": "history_item_not_found"]]),
            .json(200, ["status": "ok"]),
        ])
        let outcomes = Mutex<[ElevenLabsSpeech.HistoryCleanup]>([])
        let speech = ElevenLabsSpeech(
            client: stub.makeClient(), history: .deleteAfterSynthesis,
            onHistoryCleanup: { o in outcomes.withLock { $0.append(o) } })
        _ = try await speech.synthesize(request())
        for _ in 0..<200 where outcomes.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(outcomes.withLock { $0 } == [.deleted])
        #expect(stub.requests.count == 4)
        #expect(stub.requests.dropFirst().allSatisfy { $0.method == "DELETE" })
    }

    @Test func deleteGivesUpWhenTheItemNeverAppears() async throws {
        let stub = Stub(replies: [
            .http(200, headers: ["content-type": "audio/wav", "history-item-id": "abc123XYZ"], body: sampleWAV()),
            .json(404, ["detail": ["code": "history_item_not_found"]]),
            .json(404, ["detail": ["code": "history_item_not_found"]]),
            .json(404, ["detail": ["code": "history_item_not_found"]]),
            .json(404, ["detail": ["code": "history_item_not_found"]]),
        ])
        let outcomes = Mutex<[ElevenLabsSpeech.HistoryCleanup]>([])
        let speech = ElevenLabsSpeech(
            client: stub.makeClient(), history: .deleteAfterSynthesis,
            onHistoryCleanup: { o in outcomes.withLock { $0.append(o) } })
        _ = try await speech.synthesize(request())
        for _ in 0..<200 where outcomes.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(outcomes.withLock { $0 } == [.failed(code: "http_404")])
        #expect(stub.requests.count == 5)
    }

    @Test func deleteAfterSynthesisWithoutAHeaderReportsIt() async throws {
        let stub = Stub(replies: [.wav()])
        let outcomes = Mutex<[ElevenLabsSpeech.HistoryCleanup]>([])
        let speech = ElevenLabsSpeech(
            client: stub.makeClient(), history: .deleteAfterSynthesis,
            onHistoryCleanup: { o in outcomes.withLock { $0.append(o) } })
        _ = try await speech.synthesize(request())
        #expect(stub.requests.count == 1)
        #expect(outcomes.withLock { $0 } == [.noHistoryItemId])
    }

    @Test func aFailedDeleteNeverFailsTheSpeech() async throws {
        let stub = Stub(replies: [
            .http(200, headers: ["content-type": "audio/wav", "history-item-id": "abc"], body: sampleWAV()),
            .detail(403, "missing_permissions", "missing the permission speech_history_write"),
        ])
        let outcomes = Mutex<[ElevenLabsSpeech.HistoryCleanup]>([])
        let speech = ElevenLabsSpeech(
            client: stub.makeClient(), history: .deleteAfterSynthesis,
            onHistoryCleanup: { o in outcomes.withLock { $0.append(o) } })
        let wav = try await speech.synthesize(request())
        #expect(wav.count > 44)
        #expect(outcomes.withLock { $0 } == [.failed(code: "http_403")])
    }
}
