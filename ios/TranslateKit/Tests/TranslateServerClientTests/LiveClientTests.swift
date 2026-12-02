import Foundation
import Testing
import TranslateCore
import TranslateTestSupport
@testable import TranslateServerClient

@Suite struct LiveClientTests {
    let server = StubNuanServer()
    let identity = InMemoryDeviceIdentityStore()

    func client() -> ServerClient {
        ServerClient(baseURL: server.baseURL, identity: identity, configuration: server.configuration())
    }

    static func turn(_ speaker: LiveSpeaker = .owner) -> LiveTurnRequest {
        LiveTurnRequest(
            speaker: speaker, owner: OwnerProfile(lang: "en", gender: .male),
            other: LivePerson(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend"),
            register: .casual, audio: AudioUpload(mimeType: "audio/mp4", data: Data("m4a".utf8)),
            context: [LiveContextTurn(speaker: .other, transcript: "หิวยัง", translation: "Hungry yet?")])
    }

    static let alex = VoiceChoice(provider: .elevenlabs, voiceId: "OwnVoice0000000000001")

    @Test func aTurnIsSentAsTheContractSaysAndAnswered() async throws {
        let c = client()
        let answer = try await c.liveTurn(Self.turn())
        #expect(answer == LiveTurnResponse(heard: true, transcript: "Let's eat", translation: "ไปกินข้าวกันนะ", sourceLang: "en", targetLang: "th"))
        #expect(server.liveTurns == [Self.turn()])
        #expect(server.requests("POST /v1/live/turns").count == 1)
        let back = try await c.liveTurn(Self.turn(.other))
        #expect(back.translation == "Hungry yet?" && back.sourceLang == "th")
    }

    @Test func theWireShapeMatchesTheContract() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(Self.turn())) as? [String: Any])
        #expect(Set(json.keys) == ["speaker", "owner", "other", "register", "audio", "context"])
        #expect(json["speaker"] as? String == "owner")
        let other = try #require(json["other"] as? [String: Any])
        #expect(other["relativeAge"] as? String == "peer")
        let audio = try #require(json["audio"] as? [String: Any])
        #expect(audio["data"] as? String == Data("m4a".utf8).base64EncodedString())
        let speech = try #require(
            try JSONSerialization.jsonObject(
                with: WireJSON.encoder().encode(LiveSpeechRequest(text: "hi", lang: "en", voice: Self.alex, register: .casual)))
                as? [String: Any])
        #expect(Set(speech.keys) == ["text", "lang", "voice", "register"])
    }

    @Test func turnErrorsCarryTheirCode() async throws {
        let c = client()
        server.setLiveOutcome { _ in nil }
        await #expect(throws: ServerError.self) { _ = try await c.liveTurn(Self.turn()) }
        server.refuseNext("POST /v1/live/turns", status: 402, code: "allowance_exhausted")
        do {
            _ = try await c.liveTurn(Self.turn())
            Issue.record("expected a refusal")
        } catch let e as ServerError {
            #expect(e.code == "allowance_exhausted" && e.errorDescription == ServerMessages.allowanceUsed)
        }
        server.refuseNext("POST /v1/live/turns", status: 429, code: "too_many_requests")
        do {
            _ = try await c.liveTurn(Self.turn())
        } catch let e as ServerError {
            #expect(e.errorDescription == ServerMessages.liveBusy)
        }
    }

    @Test func speechStreamsInWholeSamples() async throws {
        let c = client()
        let stream = try await c.liveSpeech(LiveSpeechRequest(text: "ไปกินข้าวกันนะ", lang: "th", voice: Self.alex, register: .casual))
        #expect(stream.sampleRate == 24_000)
        var pieces: [Data] = []
        for try await chunk in stream.chunks { pieces.append(chunk) }
        #expect(pieces.allSatisfy { $0.count % 2 == 0 })
        #expect(pieces.count > 1, "arrives in pieces")
        #expect(pieces.reduce(Data(), +) == StubNuanServer.defaultSpeechChunks.reduce(Data(), +).prefix(4800))
        #expect(server.liveSpeeches.first?.voice == Self.alex)
    }

    @Test func speechRefusalsThrowBeforeAnyAudio() async throws {
        let c = client()
        do {
            _ = try await c.liveSpeech(LiveSpeechRequest(text: "hi", lang: "en", voice: VoiceChoice(provider: .elevenlabs, voiceId: "Nope")))
            Issue.record("expected a refusal")
        } catch let e as ServerError {
            #expect(e.code == "voice_not_allowed" && e.status == 403)
        }
        #expect(server.liveSpeeches.isEmpty)
    }

    @Test func anExpiredSessionIsRenewedForSpeechToo() async throws {
        let c = client()
        _ = try await c.status()
        server.expireSessions()
        let stream = try await c.liveSpeech(LiveSpeechRequest(text: "hi", lang: "en", voice: Self.alex))
        var bytes = 0
        for try await chunk in stream.chunks { bytes += chunk.count }
        #expect(bytes == 4800)
        #expect(server.requests("POST /v1/sessions").count == 2)
    }

    @Test func noConnectionIsUnreachable() async throws {
        let c = client()
        _ = try await c.status()
        server.offline = true
        await #expect(throws: ServerError.unreachable()) {
            _ = try await c.liveSpeech(LiveSpeechRequest(text: "hi", lang: "en", voice: Self.alex))
        }
        await #expect(throws: ServerError.self) { _ = try await c.liveTurn(Self.turn()) }
    }

    @Test func stoppingEarlyCancelsTheSpeech() async throws {
        let c = client()
        server.setSpeechChunks(Array(repeating: Data(count: 480), count: 200))
        let stream = try await c.liveSpeech(LiveSpeechRequest(text: "hi", lang: "en", voice: Self.alex))
        var seen = 0
        for try await _ in stream.chunks {
            seen += 1
            if seen == 2 { break }
        }
        #expect(seen == 2)
    }
}
