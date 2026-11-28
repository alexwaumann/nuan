import Foundation
import Testing
import TranslateCore
@testable import TranslateElevenLabs

@Suite struct SpeechRequestShapeTests {
    @Test func postsTheDocumentedRequest() async throws {
        let wav = sampleWAV()
        let stub = Stub(replies: [.wav(wav)])
        let speech = ElevenLabsSpeech(client: stub.makeClient())
        let out = try await speech.synthesize(speechRequest())
        #expect(out == wav, "the WAV is passed through unchanged")

        let r = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(r.method == "POST")
        #expect(r.url.host() == "api.elevenlabs.io")
        #expect(r.url.path() == "/v1/text-to-speech/CwhRBWXzGAHq8TQ4Fs17")
        #expect(r.query("output_format") == "wav_24000")
        #expect(r.header("xi-api-key") == stub.key)
        #expect(r.header("content-type") == "application/json")
        #expect(r.header("accept") == "audio/wav")

        let body = try r.json()
        #expect(Set(body.keys) == ["text", "model_id", "language_code", "voice_settings"])
        #expect(body["model_id"] as? String == "eleven_v4")
        #expect(body["language_code"] as? String == "th")
        #expect(body["text"] as? String == "[warm, gentle voice] สวัสดี [laughs] นะ")
        let settings = try #require(body["voice_settings"] as? [String: Any])
        #expect(settings["stability"] as? Double == 0.45)
        #expect(settings["similarity_boost"] as? Double == 0.75)
        #expect(String(decoding: r.body, as: UTF8.self).contains("ignored by ElevenLabs") == false, "style is not sent")
    }

    @Test func modelComesFromTheClosurePerCallAndBlankMeansDefault() async throws {
        let stub = Stub(replies: [.wav()])
        let model = ModelBox("eleven_v3")
        let speech = ElevenLabsSpeech(client: stub.makeClient(), model: { model.value })
        _ = try await speech.synthesize(speechRequest(tone: .sincere, register: .formal))
        model.value = "  "
        _ = try await speech.synthesize(speechRequest(lang: "en-US", tone: nil, register: nil))
        let first = try stub.requests[0].json()
        let second = try stub.requests[1].json()
        #expect(first["model_id"] as? String == "eleven_v3")
        // sincere + formal = 0.7, snapped to 0.5 / 1.0 for v3 models: 0.5.
        #expect((first["voice_settings"] as? [String: Any])?["stability"] as? Double == 0.5)
        #expect(second["model_id"] as? String == "eleven_v4")
        #expect(second["language_code"] as? String == "en")
        #expect(second["text"] as? String == "[relaxed, conversational voice] สวัสดี [laughs] นะ")
    }

    @Test func refusesAMalformedVoiceIdWithoutCalling() async throws {
        let stub = Stub(replies: [.wav()])
        let speech = ElevenLabsSpeech(client: stub.makeClient())
        for bad in ["", "../v1/user", "voice id", "Achird-?x=1", String(repeating: "a", count: 65)] {
            let e = await caughtError { _ = try await speech.synthesize(speechRequest(voice: bad)) }
            #expect(e?.message == ElevenLabsMessages.missingVoice)
        }
        #expect(stub.requests.isEmpty)
    }

    @Test func noStoredKeyFailsBeforeAnyRequest() async throws {
        let stub = Stub(replies: [.wav()])
        for key in [String?.none, "", "  \n"] {
            let speech = ElevenLabsSpeech(client: stub.makeClient(key: .some(key)))
            let e = await caughtError { _ = try await speech.synthesize(speechRequest()) }
            #expect(e?.message == ElevenLabsMessages.missingKey)
            #expect(ElevenLabsErrorKind(e!) == .missingKey)
        }
        #expect(stub.requests.isEmpty)
    }

    @Test func aNonWAVAnswerIsAnError() async throws {
        let stub = Stub(replies: [.http(200, headers: ["content-type": "audio/mpeg"], body: Data(repeating: 0xFF, count: 400))])
        let e = await caughtError { _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest()) }
        #expect(e?.message == ElevenLabsMessages.unexpectedAudio)
    }
}

final class ModelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String
    init(_ v: String) { _value = v }
    var value: String {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

@Suite struct ErrorMappingTests {
    private func speak(_ reply: StubReply, model: String = "eleven_v4") async -> (ProviderError?, Stub) {
        let stub = Stub(replies: [reply])
        let speech = ElevenLabsSpeech(client: stub.makeClient(retryDelays: []), model: { model })
        let e = await caughtError { _ = try await speech.synthesize(speechRequest()) }
        return (e, stub)
    }

    @Test func invalidKey() async {
        let (e, _) = await speak(.detail(401, "invalid_api_key", "Invalid API key"))
        #expect(e?.message == "Your ElevenLabs API key was rejected. Update it in Settings.")
        #expect(e?.retryable == false)
        #expect(ElevenLabsErrorKind(e!) == .rejectedKey)
    }

    @Test func plain401IsARejectedKey() async {
        let (e, _) = await speak(.http(401, body: Data()))
        #expect(e?.message == ElevenLabsMessages.rejectedKey)
    }

    @Test func missingPermissionNamesIt() async {
        // The live API answers 401 with status "missing_permissions".
        let (e, _) = await speak(.detail(
            401, "missing_permissions",
            "The API key you used is missing the permission text_to_speech to execute this operation."))
        #expect(e?.message == "Your ElevenLabs key doesn't have permission for this (text to speech).")
        #expect(ElevenLabsErrorKind(e!) == .missingPermission)
    }

    @Test func plain403IsAPermissionProblem() async {
        let (e, _) = await speak(.http(403, body: Data("forbidden".utf8)))
        #expect(e?.message == "Your ElevenLabs key doesn't have permission for this.")
    }

    @Test func outOfCredits() async {
        for reply in [
            StubReply.http(402, body: Data()),
            .detail(401, "quota_exceeded", "This request exceeds your quota of 40000. You have 12 credits remaining."),
            .detail(400, "quota_exceeded", "This request exceeds your quota."),
        ] {
            let (e, _) = await speak(reply)
            #expect(e?.message == "You're out of ElevenLabs credits for this month.")
            #expect(ElevenLabsErrorKind(e!) == .outOfCredits)
        }
    }

    @Test func voiceGone() async {
        for reply in [
            StubReply.detail(404, "voice_not_found", "A voice with voice_id 'x' was not found."),
            .http(404, body: Data()),
        ] {
            let (e, _) = await speak(reply)
            #expect(e?.message == "This voice is no longer in your ElevenLabs account. Pick another in Settings.")
        }
    }

    @Test func unknownModelAndUnsupportedLanguage() async {
        let (e1, _) = await speak(.detail(400, "model_not_found", "Model not found"), model: "eleven_nope")
        #expect(e1?.message == "ElevenLabs doesn't offer the model \"eleven_nope\". Check Settings > Advanced > Models.")
        let (e2, _) = await speak(
            .detail(400, "unsupported_language", "Model eleven_flash_v2 does not support language_code th"),
            model: "eleven_flash_v2")
        #expect(e2?.message.hasPrefix("The ElevenLabs model \"eleven_flash_v2\" can't speak this language.") == true)
    }

    @Test func validationErrorsAreSummarised() async {
        let (e, _) = await speak(.json(422, ["detail": [["type": "missing", "loc": ["body", "text"], "msg": "Field required"]]]))
        #expect(e?.message == "ElevenLabs error 422: text: Field required.")
    }

    @Test func theKeyNeverAppearsInAnError() async {
        for status in [400, 418, 422] {
            let stub = Stub(replies: [.wav()])
            stub.setReplies([.detail(status, "bad_request", "The key \(stub.key) looks odd")])
            let e = await caughtError {
                _ = try await ElevenLabsSpeech(client: stub.makeClient(retryDelays: [])).synthesize(speechRequest())
            }
            let message = e?.message ?? ""
            #expect(!message.isEmpty)
            #expect(!message.contains(stub.key))
            #expect(message.contains("[key]"))
        }
    }
}

@Suite struct RetryTests {
    @Test func retries429TwiceThenSucceeds() async throws {
        let stub = Stub(replies: [
            .detail(429, "too_many_concurrent_requests", "busy"), .detail(429, "system_busy", "busy"), .wav(),
        ])
        _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest())
        #expect(stub.requests.count == 3)
        #expect(stub.sleeps == [.milliseconds(1500), .seconds(4)])
    }

    @Test func honoursShortRetryAfter() async throws {
        let stub = Stub(replies: [.detail(429, "rate_limited", "slow", headers: ["Retry-After": "2"]), .wav()])
        _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest())
        #expect(stub.sleeps == [.seconds(2)])
    }

    @Test func gives500AfterThreeAttempts() async {
        let stub = Stub(replies: [.http(503, body: Data())])
        let e = await caughtError { _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest()) }
        #expect(e?.message == "ElevenLabs had a problem (error 503). Try again later.")
        #expect(e?.retryable == true)
        #expect(stub.requests.count == 3)
    }

    @Test func busyAfterRetries() async {
        let stub = Stub(replies: [.detail(429, "concurrent_limit_exceeded", "busy")])
        let e = await caughtError { _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest()) }
        #expect(e?.message == ElevenLabsMessages.busy)
        #expect(stub.requests.count == 3)
    }

    @Test func networkErrorsAreRetriedAndOfflineIsWorded() async {
        let stub = Stub(replies: [.error(.networkConnectionLost), .error(.notConnectedToInternet)])
        let e = await caughtError { _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest()) }
        #expect(stub.requests.count == 3)
        #expect(e?.message == ElevenLabsMessages.offline)
        #expect(ElevenLabsErrorKind(e!) == .offline)
    }

    @Test func timeoutsAreRetriedAndLabelled() async {
        let stub = Stub(replies: [.error(.timedOut)])
        let e = await caughtError { _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest()) }
        #expect(e?.message == "ElevenLabs took too long to answer (speech).")
        #expect(stub.requests.count == 3)
    }

    @Test func clientErrorsAreNotRetried() async {
        for reply in [StubReply.detail(401, "invalid_api_key", "x"), .http(402, body: Data()), .http(404, body: Data())] {
            let stub = Stub(replies: [reply])
            _ = await caughtError { _ = try await ElevenLabsSpeech(client: stub.makeClient()).synthesize(speechRequest()) }
            #expect(stub.requests.count == 1)
        }
    }
}
