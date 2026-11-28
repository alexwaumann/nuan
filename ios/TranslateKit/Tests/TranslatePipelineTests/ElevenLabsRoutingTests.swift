import Foundation
import Testing
import TranslateCore
import TranslateStore
@testable import TranslatePipeline

private let roger = "CwhRBWXzGAHq8TQ4Fs17"
private let rogerName = "Roger - Laid-Back, Casual, Resonant"

/// Gemini vs ElevenLabs speech through the real pipeline with fake providers.
@Suite("ElevenLabs voice routing")
struct ElevenLabsRoutingTests {
    private func useElevenLabs(_ h: Harness, voice: String? = roger, name: String? = rogerName) throws {
        try h.db.voicePreferences.save(
            VoicePreferences(provider: .elevenLabs, elevenLabsVoiceId: voice, elevenLabsVoiceName: name))
    }

    private func reply(_ h: Harness, tone: ToneID = .warm) async throws -> Render {
        let created = try await h.create(
            CreateMessageInput(direction: .reply, text: "I had such a good day", tone: .tone(tone), wantAudio: true))
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.error == nil)
        return try #require(m.renders.first)
    }

    @Test func geminiIsTheDefaultAndUnchanged() async throws {
        let h = try Harness(elevenLabsKey: "el-key")
        let r = try await reply(h)
        #expect(r.audioMediaId != nil)
        #expect(r.audioError == nil)
        #expect(r.audioVoice == "\(Voices.defaultVoice) · Gemini")
        #expect(h.elevenLabsSpeech.callCount == 0)
        let call = try #require(h.speech.calls.first)
        #expect(call.voice == Voices.defaultVoice)
        #expect(call.style == Tones.ttsStyle(for: .warm, register: .casual))
        #expect(call.tone == .warm)
        #expect(call.register == .casual)
    }

    @Test func elevenLabsSpeaksWithTheChosenVoiceToneAndRegister() async throws {
        let h = try Harness(elevenLabsKey: "el-key")
        try useElevenLabs(h)
        let r = try await reply(h, tone: .playful)
        #expect(r.audioMediaId != nil)
        #expect(r.videoCardMediaId != nil)
        #expect(r.audioError == nil)
        #expect(r.audioVoice == "Roger · ElevenLabs")
        #expect(h.speech.callCount == 0, "never Gemini")
        let call = try #require(h.elevenLabsSpeech.calls.first)
        #expect(h.elevenLabsSpeech.callCount == 1)
        #expect(call.voice == roger)
        #expect(call.tone == .playful)
        #expect(call.register == .casual)
        #expect(call.lang == "th")
        #expect(call.text == r.textForSpeech)
    }

    @Test func noKeyGivesAClearAudioErrorAndKeepsTheText() async throws {
        let h = try Harness(elevenLabsKey: nil)
        try useElevenLabs(h)
        let r = try await reply(h)
        #expect(!r.text.isEmpty)
        #expect(r.audioMediaId == nil)
        #expect(r.videoCardMediaId == nil)
        #expect(r.audioVoice == nil)
        #expect(r.audioError == "Add your ElevenLabs API key in Settings to generate audio with ElevenLabs.")
        #expect(h.speech.callCount == 0, "no silent fallback to Gemini")
        #expect(h.elevenLabsSpeech.callCount == 0)
    }

    @Test func noVoiceGivesAClearAudioError() async throws {
        let h = try Harness(elevenLabsKey: "el-key")
        try useElevenLabs(h, voice: nil, name: nil)
        let r = try await reply(h)
        #expect(r.audioError == "Pick an ElevenLabs voice in Settings.")
        #expect(r.audioMediaId == nil)
        #expect(h.speech.callCount == 0)
        #expect(h.elevenLabsSpeech.callCount == 0)
    }

    @Test func anElevenLabsFailureKeepsTheTextAndSetsAudioError() async throws {
        let h = try Harness(
            elevenLabsSpeech: FakeSpeech(failure: ProviderError(ElevenLabsMessages.outOfCredits)), elevenLabsKey: "el-key")
        try useElevenLabs(h)
        let r = try await reply(h)
        #expect(!r.text.isEmpty)
        #expect(!r.backTranslation.isEmpty)
        #expect(r.audioMediaId == nil)
        #expect(r.audioError == "Speech generation failed: You're out of ElevenLabs credits for this month.")
        #expect(h.speech.callCount == 0)
    }

    @Test func thePreferenceIsReadPerRender() async throws {
        let h = try Harness(elevenLabsKey: "el-key")
        _ = try await reply(h)
        try useElevenLabs(h)
        _ = try await reply(h)
        try h.db.voicePreferences.update { $0.provider = .gemini }
        _ = try await reply(h)
        #expect(h.speech.callCount == 2)
        #expect(h.elevenLabsSpeech.callCount == 1)
    }

    @Test func voiceSamplesAreCachedPerProviderVoiceAndLanguage() async throws {
        let h = try Harness(elevenLabsKey: "el-key")
        let th = try await h.pipeline.voiceSample(voice: roger, lang: "th", provider: .elevenLabs)
        let en = try await h.pipeline.voiceSample(voice: roger, lang: "en", provider: .elevenLabs)
        #expect(th.lastPathComponent == "elevenlabs-\(roger)-th.m4a")
        #expect(en.lastPathComponent == "elevenlabs-\(roger)-en.m4a")
        #expect(h.elevenLabsSpeech.callCount == 2)
        #expect(h.elevenLabsSpeech.calls.map(\.lang) == ["th", "en"])
        #expect(h.elevenLabsSpeech.calls.allSatisfy { $0.voice == roger && $0.tone == nil })
        #expect(h.elevenLabsSpeech.calls[0].text == (try Languages.require("th")).voiceSampleText)
        // Cached.
        _ = try await h.pipeline.voiceSample(voice: roger, lang: "th", provider: .elevenLabs)
        #expect(h.elevenLabsSpeech.callCount == 2)
        // Gemini samples are separate files and go to Gemini, whatever the current preference.
        try useElevenLabs(h)
        let kore = try await h.pipeline.voiceSample(voice: "Kore", lang: "th")
        #expect(kore.lastPathComponent == "Kore-th.m4a")
        #expect(h.speech.callCount == 1)
        #expect(h.elevenLabsSpeech.callCount == 2)
        #expect(Set([th, en, kore]).count == 3)
    }

    @Test func voiceSampleValidationIsStrictPerProvider() async throws {
        let h = try Harness(elevenLabsKey: "el-key")
        await expectPipelineError(.notFound, "Unknown voice.") {
            _ = try await h.pipeline.voiceSample(voice: roger, lang: "th", provider: .gemini)
        }
        await expectPipelineError(.notFound, "Unknown voice.") {
            _ = try await h.pipeline.voiceSample(voice: "../etc", lang: "th", provider: .elevenLabs)
        }
        #expect(h.speech.callCount == 0 && h.elevenLabsSpeech.callCount == 0)
    }

    @Test func voiceSampleWithoutAKeySaysSo() async throws {
        let h = try Harness(elevenLabsKey: nil)
        let message = await thrownMessage { _ = try await h.pipeline.voiceSample(voice: roger, lang: "en", provider: .elevenLabs) }
        #expect(message == ElevenLabsMessages.missingKey)
    }

    @Test func fakeEnvironmentHasFakeVoicesAndAccount() async throws {
        let env = try AppEnvironment.fake(inMemoryDatabase: true)
        #expect(try env.elevenLabsKeyStore.readKey() == nil)
        let voices = try await env.elevenLabs.voices()
        #expect(voices.map(\.shortName) == ["My voice", "Jessica", "Roger"])
        #expect(await env.checkElevenLabsKey("x") == .valid(FakeElevenLabsService.sampleSubscription))
        #expect(await env.checkElevenLabsKey(" ") == .invalidKey)
        #expect(env.currentVoicePreferences() == .defaults)
    }
}

/// The production wiring for ElevenLabs with a stubbed network.
@Suite("AppEnvironment ElevenLabs wiring")
struct ElevenLabsEnvironmentTests {
    @Test func liveGraphSendsSpeechToElevenLabsWithTheModelOverride() async throws {
        let key = "sk_env_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        ElevenLabsEcho.register(key)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ElevenLabsEcho.self]
        let env = try AppEnvironment.live(
            paths: .temporary(), darwinName: nil, keyStore: InMemoryKeyStore(key: "gemini"),
            elevenLabsKeyStore: InMemoryKeyStore(key: key), role: .shareExtension, sessionConfiguration: config)
        #expect(env.elevenLabs is LiveElevenLabsService)
        try env.database.voicePreferences.save(
            VoicePreferences(provider: .elevenLabs, elevenLabsVoiceId: roger, elevenLabsModel: "eleven_v4_turbo"))
        let wav = try await env.speech.synthesize(
            SpeechRequest(text: "Hi <laugh>", style: "x", voice: Voices.defaultVoice, lang: "en", tone: .sincere, register: .formal))
        #expect(wav.starts(with: Data("RIFF".utf8)))
        let r = try #require(ElevenLabsEcho.requests(for: key).first)
        #expect(r.url?.path() == "/v1/text-to-speech/\(roger)")
        let body = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
        #expect(body["model_id"] as? String == "eleven_v4_turbo")
        #expect(body["text"] as? String == "[sincere, heartfelt voice, polite and composed] Hi [laughs]")
    }

    @Test func liveGraphWithoutAnElevenLabsKeyNeverCallsTheNetwork() async throws {
        let env = try AppEnvironment.live(
            paths: .temporary(), darwinName: nil, keyStore: InMemoryKeyStore(key: "gemini"), role: .shareExtension)
        try env.database.voicePreferences.save(VoicePreferences(provider: .elevenLabs, elevenLabsVoiceId: roger))
        let message = await thrownMessage {
            _ = try await env.speech.synthesize(SpeechRequest(text: "Hi", style: "", voice: "Kore", lang: "en"))
        }
        #expect(message == ElevenLabsMessages.missingKey)
    }
}

/// Answers every ElevenLabs request with a short WAV and records it, keyed by `xi-api-key`.
final class ElevenLabsEcho: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var store: [String: [URLRequest]] = [:]
    private static let lock = NSLock()

    static func register(_ key: String) { lock.withLock { store[key] = [] } }
    static func requests(for key: String) -> [URLRequest] { lock.withLock { store[key] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "xi-api-key") ?? ""
        var copy = request
        if copy.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            copy.httpBody = data
        }
        let known = Self.lock.withLock { () -> Bool in
            guard Self.store[key] != nil else { return false }
            Self.store[key]!.append(copy)
            return true
        }
        guard known else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["content-type": "audio/wav"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: FakeSpeech.sampleWAV(seconds: 0.1))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite struct FakeEnglishRenderTests {
    @Test func englishSampleOnlyWhenAskedFor() async throws {
        let h = try Harness(reasoning: FakeReasoning(englishRenders: true))
        try h.settings { $0.ownerLang = "th"; $0.otherLang = "en" }
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "วันนี้สนุกมาก")).id)
        #expect(m.renders.first?.text == "Today was so much fun haha")
        #expect(h.speech.calls.first?.lang == "en")
        let plain = try Harness()
        try plain.settings { $0.ownerLang = "th"; $0.otherLang = "en" }
        let p = try await plain.settled(try await plain.create(CreateMessageInput(direction: .reply, text: "วันนี้สนุกมาก")).id)
        #expect(p.renders.first?.text == "วันนี้สนุกมากเลย 555")
    }
}
