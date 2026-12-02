import Foundation
import Testing
import TranslateCore
import TranslateMedia
@testable import TranslatePipeline
import TranslateServerClient
import TranslateStore

/// Audio without hardware: recordings are small files, playback collects the stream and can be
/// held until stopped.
@MainActor
final class FakeAudio: LiveAudioIO {
    var level: Float = 0
    var onInterruption: (@MainActor () -> Void)?
    var seconds: Double = 2
    var holdPlayback = false
    private(set) var activations = 0
    private(set) var deactivations = 0
    private(set) var stops = 0
    private(set) var cancelledRecordings = 0
    private(set) var played: [Data] = []
    private(set) var recording: URL?
    private var playbackWaiter: CheckedContinuation<Void, Never>?
    let directory = FileManager.default.temporaryDirectory.appending(path: "fake-audio-\(UUID().uuidString)")

    func activate() throws { activations += 1 }
    func deactivate() { deactivations += 1 }

    func startRecording() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(UUID().uuidString).m4a")
        try Data("fake m4a".utf8).write(to: url)
        recording = url
    }

    func stopRecording() async -> LiveRecording? {
        guard let url = recording else { return nil }
        recording = nil
        return LiveRecording(url: url, seconds: seconds)
    }

    func cancelRecording() {
        if let recording {
            try? FileManager.default.removeItem(at: recording)
            cancelledRecordings += 1
        }
        recording = nil
    }

    func play(_ stream: SpeechStream) async throws -> Data {
        var all = Data()
        for try await c in stream.chunks { all.append(c) }
        if holdPlayback {
            await withCheckedContinuation { playbackWaiter = $0 }
            try Task.checkCancellation()
        }
        played.append(all)
        return all
    }

    func stopPlayback() {
        stops += 1
        playbackWaiter?.resume()
        playbackWaiter = nil
    }
}

@MainActor
final class SavedPreferences {
    var all: [LivePreferences] = []
}

@MainActor
@Suite struct LiveSessionTests {
    static let roger = VoiceChoice(provider: .elevenlabs, voiceId: "CwhRBWXzGAHq8TQ4Fs17")
    static let sarah = VoiceChoice(provider: .elevenlabs, voiceId: "EXAVITQu4vr4xnSDxMaL")
    static let fah = LivePerson(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend")

    let live = FakeLive()
    let audio = FakeAudio()
    let env: AppEnvironment

    init() throws {
        env = try AppEnvironment.fake(inMemoryDatabase: true)
    }

    func conversation(
        preferences: LivePreferences = .defaults, store: Bool = true, onSave: @escaping @MainActor (LivePreferences) -> Void = { _ in }
    ) -> LiveSession {
        LiveSession(
            setup: .init(
                owner: OwnerProfile(lang: "en", gender: .male), contactId: nil, person: Self.fah, register: .casual,
                ownerWordsVoice: Self.roger, otherWordsVoice: Self.sarah),
            live: live, audio: audio, store: store ? env.liveStore : nil, preferences: preferences, savePreferences: onSave)
    }

    @Test func oneSideAtATimeAndTheOtherIsLocked() async throws {
        let c = conversation(preferences: LivePreferences(speakToOther: false, speakToOwner: false))
        try c.start()
        #expect(c.content(for: .owner) == .intro && c.content(for: .other) == .intro)
        c.press(.owner)
        #expect(c.phase == .recording(.owner))
        #expect(c.canPress(.owner) && !c.canPress(.other))
        c.press(.other)
        #expect(c.phase == .recording(.owner), "the locked side cannot start")
        await c.release(.other)
        #expect(c.phase == .recording(.owner), "nor end the other side's turn")
        await c.release(.owner)
        #expect(c.phase == .ready)
        #expect(c.content(for: .owner) == .heard("Shall we get something to eat?"))
        #expect(c.content(for: .other) == .translation("ไปหาอะไรกินกันไหม"))
        let sent = try #require(live.turns.first)
        #expect(sent.speaker == .owner && sent.register == .casual && sent.other == Self.fah)
        #expect(sent.audio.mimeType == "audio/mp4" && sent.audio.data == Data("fake m4a".utf8))
        #expect(live.speeches.isEmpty, "both switches off: nothing is spoken")
    }

    @Test func bothSidesAreLockedWhileATurnIsTranslated() async throws {
        let c = conversation()
        live.holdTurns()
        c.press(.other)
        let turn = Task { await c.release(.other) }
        while live.turns.isEmpty { await Task.yield() }
        #expect(c.phase == .translating(.other))
        #expect(!c.canPress(.owner) && !c.canPress(.other))
        c.press(.owner)
        #expect(c.phase == .translating(.other))
        c.cancelTurn()
        #expect(c.phase == .ready)
        live.releaseTurns()
        await turn.value
        #expect(c.last == nil, "a cancelled turn is dropped")
        #expect(try env.database.live.conversations().isEmpty)
    }

    @Test func theListenersSwitchSpeaksTheTranslationInTheSpeakersVoice() async throws {
        let c = conversation()
        c.press(.owner)
        await c.release(.owner)
        #expect(c.phase == .speaking(to: .other))
        await c.waitForSpeech()
        #expect(c.phase == .ready)
        let speech = try #require(live.speeches.first)
        #expect(speech.voice == Self.roger, "the owner's words in the owner's voice")
        #expect(speech.text == "ไปหาอะไรกินกันไหม" && speech.lang == "th" && speech.register == .casual)
        #expect(audio.played.count == 1 && !audio.played[0].isEmpty)

        c.press(.other)
        await c.release(.other)
        await c.waitForSpeech()
        #expect(live.speeches.last?.voice == Self.sarah)
        #expect(live.speeches.last?.lang == "en" && live.speeches.last?.register == nil, "her words keep her own register")
    }

    @Test func switchesAreIndependentAndRemembered() async throws {
            let saved = SavedPreferences()
        let c = conversation(onSave: { saved.all.append($0) })
        c.setSpeaks(false, to: .other)
        #expect(!c.speaks(to: .other) && c.speaks(to: .owner))
        #expect(saved.all.last == LivePreferences(speakToOther: false, speakToOwner: true))
        c.press(.owner)
        await c.release(.owner)
        #expect(c.phase == .ready && live.speeches.isEmpty, "her half only reads")
        #expect(!c.canReplay(.other), "no replay when the switch is off")
        c.press(.other)
        await c.release(.other)
        await c.waitForSpeech()
        #expect(live.speeches.count == 1, "his half still speaks")
    }

    @Test func replayPlaysTheLastOneAgainWithoutAskingTheServer() async throws {
        let c = conversation()
        c.press(.other)
        await c.release(.other)
        await c.waitForSpeech()
        #expect(c.canReplay(.owner) && !c.canReplay(.other), "only the listener's half replays")
        c.replay(.owner)
        #expect(c.phase == .speaking(to: .owner))
        await c.waitForSpeech()
        #expect(live.speeches.count == 1, "replayed from memory")
        #expect(audio.played.count == 2 && audio.played[0] == audio.played[1])
    }

    @Test func pressingStopsTheSpeechAtOnce() async throws {
        let c = conversation()
        audio.holdPlayback = true
        c.press(.owner)
        await c.release(.owner)
        while audio.played.isEmpty, c.phase == .speaking(to: .other), audio.stops == 0 {
            await Task.yield()
            if live.speeches.count == 1 { break }
        }
        #expect(c.phase == .speaking(to: .other))
        #expect(c.canPress(.other) && c.canPress(.owner))
        c.stopSpeaking()
        #expect(c.phase == .ready)
        c.replay(.other)
        #expect(c.phase == .speaking(to: .other))
        let stopsBefore = audio.stops
        c.press(.other)
        #expect(audio.stops > stopsBefore)
        #expect(c.phase == .recording(.other))
        await c.release(.other)
    }

    @Test func shortHoldsAndSilenceAreToldNotSent() async throws {
        let c = conversation()
        audio.seconds = 0.2
        c.press(.other)
        await c.release(.other)
        #expect(c.notice?.side == .other && c.notice?.notice == .holdLonger)
        #expect(live.turns.isEmpty)

        audio.seconds = 2
        live.script(nil)
        c.press(.other)
        await c.release(.other)
        #expect(c.notice?.notice == .didntCatch)
        #expect(c.last == nil && c.phase == .ready)
        #expect(try env.database.live.conversations().isEmpty)
    }

    @Test func aFailedTurnSaysSoOnTheSpeakersHalf() async throws {
        let c = conversation()
        live.failTurns(ServerError(code: "allowance_exhausted", status: 402))
        c.press(.owner)
        await c.release(.owner)
        #expect(c.phase == .ready)
        #expect(c.notice?.side == .owner)
        #expect(c.notice?.notice == .failed(detail: ServerMessages.allowanceUsed))
        live.failTurns(nil)
        c.press(.owner)
        #expect(c.notice == nil, "a new turn clears it")
        await c.release(.owner)
        #expect(c.last != nil)
    }

    @Test func turnsAreSavedWithTheirRecordingAndGiveContext() async throws {
        let c = conversation(preferences: LivePreferences(speakToOther: false, speakToOwner: false))
        c.press(.owner)
        await c.release(.owner)
        c.register = .polite
        c.press(.other)
        await c.release(.other)
        c.press(.owner)
        await c.release(.owner)

        #expect(live.turns[1].context == [
            LiveContextTurn(speaker: .owner, transcript: "Shall we get something to eat?", translation: "ไปหาอะไรกินกันไหม")
        ])
        #expect(live.turns[2].context?.count == 2)
        #expect(live.turns[2].register == .polite, "formality applies from the next turn")

        let conversations = try env.database.live.conversations()
        #expect(conversations.count == 1)
        #expect(conversations.first?.id == c.conversationId && conversations.first?.turnCount == 3)
        let turns = try env.database.live.turns(c.conversationId)
        #expect(turns.map(\.speaker) == [.owner, .other, .owner])
        #expect(turns.map(\.register) == [.casual, .polite, .polite])
        #expect(turns[1].transcript == "ดีเลย หิวมากแล้ว" && turns[1].translation == "Good idea, I'm really hungry.")
        let mediaId = try #require(turns[0].audioMediaId)
        let recording = try #require(try env.media.resolve(mediaId))
        #expect(recording.kind == .liveAudio)
        #expect(try Data(contentsOf: recording.url) == Data("fake m4a".utf8))
        #expect(turns[0].audioSeconds == 2)
        #expect(c.savedTurns.count == 3)
    }

    @Test func suspendingStopsEverythingAndTheNextPressReopensTheAudio() async throws {
        let c = conversation()
        try c.start()
        c.press(.owner)
        c.suspend()
        #expect(c.phase == .ready)
        #expect(audio.cancelledRecordings == 1 && audio.deactivations == 1)
        await c.release(.owner)
        #expect(live.turns.isEmpty)
        // An interruption from the audio system does the same.
        c.press(.other)
        #expect(audio.activations == 2)
        audio.onInterruption?()
        #expect(c.phase == .ready && audio.cancelledRecordings == 2)
    }

    @Test func defaultVoicesFollowThePeople() {
        let catalog = VoiceCatalogResponse(
            languages: [], defaultVoice: VoiceChoice(provider: .gemini, voiceId: "Achird"),
            voices: [
                ServerVoice(provider: .gemini, voiceId: "Kore", label: "Kore", sound: "female"),
                ServerVoice(provider: .elevenlabs, voiceId: "Roger", label: "Roger", sound: "male"),
                ServerVoice(provider: .elevenlabs, voiceId: "George", label: "George", sound: "male"),
                ServerVoice(provider: .elevenlabs, voiceId: "Sarah", label: "Sarah", sound: "female"),
            ])
        var d = LiveVoices.defaults(catalog: catalog, ownerGender: .male, otherGender: .female)
        #expect(d.ownerWords?.voiceId == "Roger" && d.otherWords?.voiceId == "Sarah")
        d = LiveVoices.defaults(catalog: catalog, ownerGender: .male, otherGender: .male)
        #expect(d.ownerWords?.voiceId == "Roger" && d.otherWords?.voiceId == "George", "two different voices")
        d = LiveVoices.defaults(catalog: catalog, ownerGender: .female, otherGender: .neutral)
        #expect(d.ownerWords?.voiceId == "Sarah" && d.otherWords?.voiceId == "Roger")
        var withOwn = catalog
        withOwn.voices.append(ServerVoice(provider: .elevenlabs, voiceId: "Own", label: "Alex", granted: true))
        d = LiveVoices.defaults(catalog: withOwn, ownerGender: .male, otherGender: .female)
        #expect(d.ownerWords?.voiceId == "Own", "the owner's own voice first")
        #expect(LiveVoices.defaults(catalog: nil, ownerGender: .male, otherGender: .female).ownerWords == nil)
        #expect(LiveVoices.resolve(id: "George", default: d.ownerWords, catalog: catalog)?.voiceId == "George")
        #expect(LiveVoices.resolve(id: "Gone", default: d.otherWords, catalog: catalog)?.voiceId == "Sarah")
    }
}
