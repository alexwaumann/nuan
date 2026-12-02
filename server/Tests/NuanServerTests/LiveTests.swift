import Fluent
import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

@Suite struct LiveTurnTests {
    func turn(_ s: TestServer, _ d: TestDevice, _ body: LiveTurnRequest = Samples.liveTurn()) async throws -> TestingHTTPResponse {
        try await s.send(.POST, "/v1/live/turns", headers: d.headers, json: body)
    }

    @Test func aTurnReturnsTheTranscriptAndTheTranslationAndLogsUsage() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let res = try await turn(s, d)
            #expect(res.status == .ok, "\(res.body.string)")
            let answer = try s.decode(LiveTurnResponse.self, res)
            #expect(answer.heard)
            #expect(answer.transcript.hasSuffix("ไปกินข้าวกัน"))
            #expect(answer.translation.hasSuffix("Let's go eat"))
            #expect(answer.sourceLang == "th" && answer.targetLang == "en")

            // One call, with the audio, the live label and the configured thinking level.
            let call = try #require(s.reasoning.calls.last)
            #expect(s.reasoning.calls.count == 1)
            #expect(call.label == "live-turn")
            #expect(call.effort == .low)
            #expect(call.audio?.inlineData != nil)
            #expect(call.schemaJSON == LiveTurnOutput.schemaJSON)
            #expect(call.system.contains("never a participant"))
            #expect(call.prompt.contains("MARKER-HISTORY hi"))

            // Usage: one row of kind "live"; no job rows.
            let rows = try await UsageCallRecord.query(on: s.app.db).all()
            #expect(rows.count == 1)
            let row = try #require(rows.first)
            #expect(row.jobKind == "live" && row.stage == "live-turn" && row.deviceID == d.id && row.jobID == nil)
            #expect(row.priced && row.costUSD > 0)
            #expect(row.inputAudioTokens == 500)
            // 1000 text and 500 audio tokens in at $1.50/M, 200 out and 100 thought at $7.50/M.
            #expect(abs(row.costUSD - (1500 * 1.5 + 300 * 7.5) / 1_000_000) < 1e-12)
            #expect(try await JobRecord.query(on: s.app.db).count() == 0)
        }
    }

    @Test func theOwnersTurnGoesIntoTheOtherLanguageWithTheChosenFormality() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let res = try await turn(s, d, Samples.liveTurn(speaker: .owner, register: .polite))
            #expect(res.status == .ok)
            let answer = try s.decode(LiveTurnResponse.self, res)
            #expect(answer.sourceLang == "en" && answer.targetLang == "th")
            let call = try #require(s.reasoning.calls.last)
            #expect(call.system.contains("The attached audio is the owner speaking English to MARKER-CONTACT Fah"))
            #expect(call.system.contains("Use ครับ as the polite particle"))
        }
    }

    @Test func nothingHeardIsAnAnswerNotAnError() async throws {
        let reasoning = StubReasoning(["live-turn": [#"{"transcript":"","translation":""}"#]])
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let res = try await turn(s, d)
            #expect(res.status == .ok)
            let answer = try s.decode(LiveTurnResponse.self, res)
            #expect(!answer.heard && answer.transcript.isEmpty && answer.translation.isEmpty)
        }
    }

    @Test func invalidOutputTwiceIsABadGateway() async throws {
        let reasoning = StubReasoning(["live-turn": [#"{"transcript":3}"#]])
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let res = try await turn(s, d)
            #expect(res.status == .badGateway)
            #expect(s.errorCode(res) == "invalid_output")
            #expect(s.reasoning.calls.count == 2, "one corrective retry")
        }
    }

    @Test func aFailingProviderIsUnavailableAndTheFailedCallIsLogged() async throws {
        let reasoning = StubReasoning(["live-turn": ["FAIL"]])
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let res = try await turn(s, d)
            #expect(res.status == .badGateway || res.status == .serviceUnavailable)
            #expect(s.errorCode(res) == "provider_unavailable")
            #expect(!res.body.string.contains("boom"), "provider wording is not passed on")
            let rows = try await UsageCallRecord.query(on: s.app.db).all()
            #expect(rows.allSatisfy { $0.jobKind == "live" && $0.outcome == "failure" })
        }
    }

    @Test func turnsAreCappedInLengthAndSize() async throws {
        var config = ServerConfig()
        config.live.maxAudioBytes = 200_000
        config.live.maxRequestBytes = 400_000
        // Through a real HTTP server: the body limit is enforced while the body streams in.
        try await TestServer.with(config: config, method: .running(port: 0)) { s in
            let d = try await s.signIn()
            // 2.5 s of 24 kHz 16-bit WAV is 120 KB: fine. 5 s is 240 KB: over the audio cap.
            #expect(try await turn(s, d, Samples.liveTurn(seconds: 2.5)).status == .ok)
            let large = try await turn(s, d, Samples.liveTurn(seconds: 5))
            #expect(large.status == .payloadTooLarge)
            #expect(s.errorCode(large) == "audio_too_large")
            // 8 s of WAV: base64 is over the request body cap.
            let body = try await turn(s, d, Samples.liveTurn(seconds: 8))
            #expect(body.status == .payloadTooLarge)
            #expect(s.errorCode(body) == "request_too_large")
        }
        var long = ServerConfig()
        long.live.maxTurnSeconds = 3
        try await TestServer.with(config: long) { s in
            let d = try await s.signIn()
            #expect(try await turn(s, d, Samples.liveTurn(seconds: 4)).status == .ok, "one second of slack")
            let res = try await turn(s, d, Samples.liveTurn(seconds: 4.5))
            #expect(res.status == .payloadTooLarge)
            #expect(s.errorCode(res) == "audio_too_long")
        }
    }

    @Test func malformedTurnsAreRefusedWithoutEchoingThem() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            var sameLanguage = Samples.liveTurn()
            sameLanguage.other.lang = "en"
            #expect(s.errorCode(try await turn(s, d, sameLanguage)) == "invalid_request")

            var unknown = Samples.liveTurn()
            unknown.other.lang = "xx"
            #expect(s.errorCode(try await turn(s, d, unknown)) == "unsupported_language")

            let tooMuchContext = Samples.liveTurn(
                context: Array(repeating: LiveContextTurn(speaker: .owner, transcript: "a", translation: "b"), count: 7))
            #expect(s.errorCode(try await turn(s, d, tooMuchContext)) == "invalid_request")

            let longContext = Samples.liveTurn(
                context: [LiveContextTurn(speaker: .owner, transcript: String(repeating: "x", count: 1001), translation: "b")])
            let res = try await turn(s, d, longContext)
            #expect(s.errorCode(res) == "invalid_request")
            #expect(!res.body.string.contains("xxxx"))

            var mp3 = Samples.liveTurn()
            mp3.audio.mimeType = "audio/mpeg"
            #expect(try await turn(s, d, mp3).status == .unsupportedMediaType)

            var garbage = Samples.liveTurn()
            garbage.audio.data = Data("MARKER-AUDIO not a wav".utf8)
            let unreadable = try await turn(s, d, garbage)
            #expect(s.errorCode(unreadable) == "audio_unreadable")
            #expect(s.reasoning.calls.isEmpty, "nothing reached the model")
        }
    }

    @Test func turnsAreRateLimitedPerMinuteAndPerDay() async throws {
        var config = ServerConfig()
        config.live.turnsPerMinute = 2
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            #expect(try await turn(s, d).status == .ok)
            #expect(try await turn(s, d).status == .ok)
            let third = try await turn(s, d)
            #expect(third.status == .tooManyRequests)
            #expect(s.errorCode(third) == "rate_limited")
            #expect(third.headers.first(name: .retryAfter) != nil)
            // Another device is not affected.
            let other = try await s.signIn()
            #expect(try await turn(s, other).status == .ok)
        }
        var daily = ServerConfig()
        daily.live.turnsPerDay = 1
        try await TestServer.with(config: daily) { s in
            let d = try await s.signIn()
            #expect(try await turn(s, d).status == .ok)
            #expect(s.errorCode(try await turn(s, d)) == "rate_limited")
        }
    }

    @Test func turnsCountAgainstTheAllowance() async throws {
        var config = ServerConfig()
        config.plans.standardAllowanceUSD = 0.0001
        config.live.turnEstimateUSD = 0.001
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            let refused = try await turn(s, d)
            #expect(refused.status == .paymentRequired)
            #expect(s.errorCode(refused) == "allowance_exhausted")
            try await s.setPlan(d, .unlimited)
            #expect(try await turn(s, d).status == .ok)
        }
        // Spent live usage counts like any other.
        var spent = ServerConfig()
        spent.plans.standardAllowanceUSD = 0.004
        spent.live.turnEstimateUSD = 0
        try await TestServer.with(config: spent) { s in
            let d = try await s.signIn()
            #expect(try await turn(s, d).status == .ok)  // about $0.0035
            #expect(s.errorCode(try await turn(s, d)) == "allowance_exhausted")
        }
    }

    @Test func liveSettingsComeFromTheConfig() async throws {
        var config = ServerConfig()
        config.live.thinking = "medium"
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            _ = try await turn(s, d)
            #expect(s.reasoning.calls.last?.effort == .medium)
        }
        var bad = ServerConfig()
        bad.live.thinking = "lots"
        bad.live.speechModel = "eleven_v9"
        let problems = bad.problems()
        #expect(problems.contains { $0.contains("live.thinking") })
        #expect(problems.contains { $0.contains("eleven_v9") })
        let partial = try JSONDecoder().decode(ServerConfig.self, from: Data(#"{"live":{"turnsPerMinute":5}}"#.utf8))
        #expect(partial.live.turnsPerMinute == 5)
        #expect(partial.live.model == "gemini-4-hydrogen" && partial.live.speechModel == "eleven_v4_turbo")
        #expect(ServerConfig().problems().isEmpty)
    }
}

@Suite struct LiveSpeechTests {
    static let roger = VoiceChoice(provider: .elevenlabs, voiceId: "CwhRBWXzGAHq8TQ4Fs17")

    func speak(_ s: TestServer, _ d: TestDevice, _ body: LiveSpeechRequest) async throws -> TestingHTTPResponse {
        try await s.send(.POST, "/v1/live/speech", headers: d.headers, json: body)
    }

    @Test func speechStreamsPCMAndLogsUsage() async throws {
        try await TestServer.with(method: .running(port: 0)) { s in
            let d = try await s.signIn()
            let res = try await speak(s, d, LiveSpeechRequest(text: "ไปกินข้าวกันนะ 555", lang: "th", voice: Self.roger, register: .casual))
            #expect(res.status == .ok, "\(res.body.string)")
            #expect(res.headers.contentType?.type == "audio" && res.headers.contentType?.subType == "pcm")
            #expect(res.headers.first(name: "X-Sample-Rate") == "24000")
            #expect(Data(buffer: res.body) == StubStreamingSpeech.chunks.reduce(Data(), +))

            let call = try #require(s.liveSpeech.calls.first)
            #expect(call.voice == "CwhRBWXzGAHq8TQ4Fs17" && call.lang == "th" && call.register == .casual)
            #expect(call.text == "ไปกินข้าวกันนะ <laugh>", "the speech text is cleaned up as for any speech")

            // The usage row is written when the stream ends.
            var rows: [UsageCallRecord] = []
            for _ in 0..<50 {
                rows = try await UsageCallRecord.query(on: s.app.db).all()
                if !rows.isEmpty { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let row = try #require(rows.first)
            #expect(row.jobKind == "live" && row.stage == "speech" && row.model == "eleven_v4_turbo")
            #expect(row.characters == call.text.unicodeScalars.count)
            #expect(row.priced && abs(row.costUSD - Double(call.text.unicodeScalars.count) * 0.04 / 1000) < 1e-12)
        }
    }

    @Test func onlyVoicesThisDeviceMayUse() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let gemini = try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: VoiceChoice(provider: .gemini, voiceId: "Kore")))
            #expect(gemini.status == .badRequest)
            let stranger = VoiceChoice(provider: .elevenlabs, voiceId: "OwnVoice0000000000001")
            let refused = try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: stranger))
            #expect(refused.status == .forbidden)
            #expect(s.errorCode(refused) == "voice_not_allowed")
            #expect(s.liveSpeech.calls.isEmpty)

            // Granted to this device only.
            try await VoiceGrantRecord(
                deviceID: try #require(d.id), provider: .elevenlabs, voiceID: stranger.voiceId, label: "Alex", createdAt: Date()
            ).create(on: s.app.db)
            #expect(try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: stranger)).status == .ok)
            let other = try await s.signIn()
            #expect(s.errorCode(try await speak(s, other, LiveSpeechRequest(text: "hi", lang: "en", voice: stranger))) == "voice_not_allowed")
        }
    }

    @Test func speechChecksTextLimitsAndAvailability() async throws {
        var config = ServerConfig()
        config.live.maxSpeechCharacters = 10
        config.live.speechPerMinute = 1
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            #expect(s.errorCode(try await speak(s, d, LiveSpeechRequest(text: "  ", lang: "en", voice: Self.roger))) == "invalid_request")
            let long = try await speak(s, d, LiveSpeechRequest(text: "MARKER-TRANSLATION far too long", lang: "en", voice: Self.roger))
            #expect(s.errorCode(long) == "invalid_request")
            #expect(!long.body.string.contains("MARKER"))
            #expect(try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: Self.roger)).status == .ok)
            #expect(s.errorCode(try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: Self.roger))) == "rate_limited")
        }
        try await TestServer.with(withLiveSpeech: false) { s in
            let d = try await s.signIn()
            let res = try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: Self.roger))
            #expect(res.status == .serviceUnavailable)
            #expect(s.errorCode(res) == "speech_unavailable")
        }
    }

    @Test func aRefusedSpeechCallIsAnErrorAnswer() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            s.liveSpeech.failure.withLock { $0 = ProviderError("MARKER-DETAIL out of credits") }
            let res = try await speak(s, d, LiveSpeechRequest(text: "hi", lang: "en", voice: Self.roger))
            #expect(res.status == .badGateway)
            #expect(s.errorCode(res) == "provider_error")
            #expect(!res.body.string.contains("MARKER"))
        }
    }

    @Test func speechCountsAgainstTheAllowance() async throws {
        var config = ServerConfig()
        config.plans.standardAllowanceUSD = 0.00001  // under one character of eleven_v4_turbo... times 1000
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            let res = try await speak(s, d, LiveSpeechRequest(text: "hello there", lang: "en", voice: Self.roger))
            #expect(s.errorCode(res) == "allowance_exhausted")
        }
    }
}

@Suite struct LivePrivacyTests {
    static let markers = [
        "MARKER-CONTACT", "MARKER-NOTES", "MARKER-HISTORY", "MARKER-TRANSCRIPT", "MARKER-TRANSLATION", "MARKER-AUDIO",
        "MARKER-SPOKEN", "ไปกินข้าว", "Chiang Mai", "girlfriend",
    ]

    @Test func liveContentNeverReachesTheDatabaseOrTheLogs() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nuan-live-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "nuan.sqlite").path
        var tokens: [String] = []
        try await TestServer.with(sqliteFile: file, method: .running(port: 0)) { s in
            let d = try await s.signIn()
            tokens.append(try #require(d.token))
            let turn = try await s.send(.POST, "/v1/live/turns", headers: d.headers, json: Samples.liveTurn())
            #expect(turn.status == .ok)
            #expect(turn.body.string.contains("MARKER-TRANSLATION"), "the answer carries the content")
            let speech = try await s.send(
                .POST, "/v1/live/speech", headers: d.headers,
                json: LiveSpeechRequest(text: "MARKER-SPOKEN ไปกินข้าวกัน", lang: "th", voice: LiveSpeechTests.roger))
            #expect(speech.status == .ok)
            // A refused turn too (its body is decoded, then rejected).
            var bad = Samples.liveTurn()
            bad.other.lang = "en"
            #expect(try await s.send(.POST, "/v1/live/turns", headers: d.headers, json: bad).status == .badRequest)
            for _ in 0..<50 where try await UsageCallRecord.query(on: s.app.db).count() < 2 {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try await UsageCallRecord.query(on: s.app.db).count() == 2)

            var bytes = Data()
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
                bytes.append(try Data(contentsOf: dir.appending(path: name)))
            }
            for m in Self.markers {
                #expect(bytes.range(of: Data(m.utf8)) == nil, "\(m) found in the database files")
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { $0.hasPrefix("nuan.sqlite") })
            #expect(!FileManager.default.fileExists(atPath: s.dataDirectory.path), "no files in the data directory")
        }
        let logs = LogStore.shared.all
        #expect(logs.contains { $0.contains("live_turn") } && logs.contains { $0.contains("live_speech") }, "the capture works")
        for m in Self.markers + tokens {
            let hits = logs.filter { $0.contains(m) }
            #expect(hits.isEmpty, "\(m) found in the logs: \(hits.prefix(3).map { String($0.prefix(400)) })")
        }
    }
}
