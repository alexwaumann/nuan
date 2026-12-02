import Foundation
import Observation
import TranslateCore
import TranslateMedia
import TranslateServerClient
import TranslateStore

/// One live, in-person conversation over one phone (the screen's model): two halves, one per person, strictly turn by
/// turn. Holding a half's button records that person; letting go sends the turn, shows the
/// transcript on the speaker's half and the translation on the listener's, saves the turn, and
/// speaks the translation when the listener's voice switch is on. While one side holds its button
/// the other is locked; while a turn is being translated both are. Pressing a button stops any
/// speech at once.
@MainActor
@Observable
public final class LiveSession {
    /// What the conversation is doing.
    public enum Phase: Equatable, Sendable {
        case ready
        /// This side is holding its button.
        case recording(LiveSpeaker)
        /// This side's turn is being translated.
        case translating(LiveSpeaker)
        /// The translation is being spoken to this side.
        case speaking(to: LiveSpeaker)
    }

    /// Something to tell the side that just spoke.
    public enum Notice: Equatable, Sendable {
        /// Nothing intelligible was heard.
        case didntCatch
        /// The button was let go almost at once.
        case holdLonger
        /// The turn could not be translated; the owner's half shows `detail`.
        case failed(detail: String)
    }

    /// The last turn, as both halves show it.
    public struct Exchange: Equatable, Sendable {
        public var speaker: LiveSpeaker
        public var transcript: String
        public var translation: String
        public var sourceLang: String
        public var targetLang: String
        public var register: Register
    }

    /// What a half shows in its main area.
    public enum Content: Equatable, Sendable {
        /// Before the first turn: what the phone does, in that side's language.
        case intro
        /// This side spoke last: what the phone heard.
        case heard(String)
        /// The other side spoke last: what they mean.
        case translation(String)
    }

    /// Everything fixed for the conversation.
    public struct Setup: Sendable {
        public var owner: OwnerProfile
        /// The saved person, if one was picked.
        public var contactId: String?
        public var person: LivePerson
        public var register: Register
        /// The ElevenLabs voices that speak each side's words.
        public var ownerWordsVoice: VoiceChoice?
        public var otherWordsVoice: VoiceChoice?

        public init(
            owner: OwnerProfile, contactId: String?, person: LivePerson, register: Register, ownerWordsVoice: VoiceChoice?,
            otherWordsVoice: VoiceChoice?
        ) {
            self.owner = owner
            self.contactId = contactId
            self.person = person
            self.register = register
            self.ownerWordsVoice = ownerWordsVoice
            self.otherWordsVoice = otherWordsVoice
        }

        public func lang(of side: LiveSpeaker) -> String { side == .owner ? owner.lang : person.lang }
    }

    public let setup: Setup
    public private(set) var phase: Phase = .ready
    public private(set) var last: Exchange?
    /// For the side that spoke last.
    public private(set) var notice: (side: LiveSpeaker, notice: Notice)?
    /// Why the last translation could not be spoken (owner's language), until the next turn.
    public private(set) var speechError: String?
    /// The formality of the owner's words, from the next turn on.
    public var register: Register
    public private(set) var preferences: LivePreferences
    /// Turns saved so far.
    public private(set) var savedTurns: [LiveTurn] = []
    /// Why saving failed, if it did (the conversation goes on).
    public private(set) var saveError: String?

    public var level: Float { audio.level }

    @ObservationIgnored private let live: any LiveInterpreting
    @ObservationIgnored private let audio: any LiveAudioIO
    @ObservationIgnored private let store: LiveTurnStore?
    @ObservationIgnored private let savePreferences: @MainActor (LivePreferences) -> Void
    @ObservationIgnored private let conversation: NewLiveConversation
    @ObservationIgnored private var context: [LiveContextTurn] = []
    @ObservationIgnored private var audioActive = false
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var speakTask: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    /// The last translation's speech, for replay without asking the server again.
    @ObservationIgnored private var lastSpeech: (exchange: Exchange, rate: Int, pcm: Data)?

    public init(
        setup: Setup, live: any LiveInterpreting, audio: any LiveAudioIO, store: LiveTurnStore?, preferences: LivePreferences,
        savePreferences: @escaping @MainActor (LivePreferences) -> Void = { _ in }
    ) {
        self.setup = setup
        self.live = live
        self.audio = audio
        self.store = store
        self.preferences = preferences
        self.savePreferences = savePreferences
        self.register = setup.register
        self.conversation = NewLiveConversation(
            contactId: setup.contactId, ownerLang: setup.owner.lang, otherLang: setup.person.lang, person: setup.person)
        audio.onInterruption = { [weak self] in self?.suspend() }
    }

    /// The id the conversation is saved under (once it has a turn).
    public var conversationId: String { conversation.id }

    // MARK: State for the halves

    /// Whether `side` may press its button now (pressing while the phone speaks stops it).
    public func canPress(_ side: LiveSpeaker) -> Bool {
        switch phase {
        case .ready, .speaking: true
        case .recording(let s): s == side
        case .translating: false
        }
    }

    public func isRecording(_ side: LiveSpeaker) -> Bool { phase == .recording(side) }

    public func content(for side: LiveSpeaker) -> Content {
        guard let last else { return .intro }
        return last.speaker == side ? .heard(last.transcript) : .translation(last.translation)
    }

    public func speaks(to side: LiveSpeaker) -> Bool { preferences.speaks(to: side) }

    /// The voice that speaks translations shown on `side` (the other side's words).
    public func voice(for side: LiveSpeaker) -> VoiceChoice? {
        side == .other ? setup.ownerWordsVoice : setup.otherWordsVoice
    }

    /// A replay button on `side`: its switch is on and it shows a translation.
    public func canReplay(_ side: LiveSpeaker) -> Bool {
        guard speaks(to: side), voice(for: side) != nil, let last, last.speaker != side else { return false }
        switch phase {
        case .ready, .speaking: return true
        default: return false
        }
    }

    // MARK: Lifecycle

    /// Opens the audio. Call when the conversation appears; pressing a button calls it again
    /// after an interruption.
    public func start() throws {
        try audio.activate()
        audioActive = true
    }

    /// Stops recording, translating and speaking at once and closes the audio: the app went to
    /// the background, a call came in, or the screen closed. A turn being translated is dropped.
    public func suspend() {
        limitTask?.cancel()
        limitTask = nil
        turnTask?.cancel()
        turnTask = nil
        speakTask?.cancel()
        speakTask = nil
        audio.cancelRecording()
        audio.stopPlayback()
        if audioActive { audio.deactivate() }
        audioActive = false
        phase = .ready
    }

    /// Ends the conversation (the saved turns stay).
    public func end() { suspend() }

    // MARK: Turns

    /// `side` started holding its button.
    public func press(_ side: LiveSpeaker) {
        guard canPress(side), phase != .recording(side) else { return }
        speakTask?.cancel()
        speakTask = nil
        audio.stopPlayback()
        notice = nil
        do {
            if !audioActive { try start() }
            try audio.startRecording()
        } catch {
            notice = (side, .failed(detail: error.localizedDescription))
            phase = .ready
            return
        }
        phase = .recording(side)
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LiveLimits.maxTurnSeconds))
            guard !Task.isCancelled, let self, self.phase == .recording(side) else { return }
            await self.release(side)
        }
    }

    /// `side` let go: the turn is sent. Returns once it is translated (and saved), not spoken.
    public func release(_ side: LiveSpeaker) async {
        guard phase == .recording(side) else { return }
        limitTask?.cancel()
        limitTask = nil
        phase = .translating(side)
        guard let recording = await audio.stopRecording() else {
            phase = .ready
            return
        }
        guard phase == .translating(side) else {
            // Suspended while the recording was being closed.
            try? FileManager.default.removeItem(at: recording.url)
            return
        }
        guard recording.seconds >= LiveLimits.minTurnSeconds else {
            try? FileManager.default.removeItem(at: recording.url)
            notice = (side, .holdLonger)
            phase = .ready
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.translate(side, recording)
        }
        turnTask = task
        await task.value
    }

    /// Drops the turn being translated.
    public func cancelTurn() {
        guard case .translating = phase else { return }
        turnTask?.cancel()
        turnTask = nil
        phase = .ready
    }

    private func translate(_ side: LiveSpeaker, _ recording: LiveRecording) async {
        let register = self.register
        let response: LiveTurnResponse
        do {
            let data = try Data(contentsOf: recording.url)
            let request = LiveTurnRequest(
                speaker: side, owner: setup.owner, other: setup.person, register: register,
                audio: AudioUpload(mimeType: MediaStore.mime(forExtension: recording.url.pathExtension), data: data), context: Array(context.suffix(LiveLimits.maxContextTurns)))
            response = try await live.liveTurn(request)
        } catch {
            try? FileManager.default.removeItem(at: recording.url)
            guard !Task.isCancelled, !(error is CancellationError), phase == .translating(side) else { return }
            notice = (side, .failed(detail: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            phase = .ready
            return
        }
        guard !Task.isCancelled, phase == .translating(side) else {
            try? FileManager.default.removeItem(at: recording.url)
            return
        }
        guard response.heard, !response.translation.isEmpty else {
            try? FileManager.default.removeItem(at: recording.url)
            notice = (side, .didntCatch)
            phase = .ready
            return
        }
        let exchange = Exchange(
            speaker: side, transcript: response.transcript, translation: response.translation, sourceLang: response.sourceLang,
            targetLang: response.targetLang, register: register)
        last = exchange
        speechError = nil
        lastSpeech = nil
        context.append(LiveContextTurn(speaker: side, transcript: response.transcript, translation: response.translation))
        if context.count > LiveLimits.maxContextTurns { context.removeFirst(context.count - LiveLimits.maxContextTurns) }
        save(exchange, recording: recording)
        let listener = side.opposite
        if speaks(to: listener), voice(for: listener) != nil {
            speak(exchange, to: listener)
        } else {
            phase = .ready
        }
    }

    private func save(_ e: Exchange, recording: LiveRecording) {
        guard let store else {
            try? FileManager.default.removeItem(at: recording.url)
            return
        }
        do {
            let turn = try store.save(
                NewLiveTurn(
                    speaker: e.speaker, sourceLang: e.sourceLang, targetLang: e.targetLang, register: e.register,
                    transcript: e.transcript, translation: e.translation),
                recording: recording, in: conversation)
            savedTurns.append(turn)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    // MARK: Voice

    /// Turns `side`'s voice switch on or off (remembered). Turning it off stops speech to it.
    public func setSpeaks(_ on: Bool, to side: LiveSpeaker) {
        preferences.setSpeaks(on, to: side)
        savePreferences(preferences)
        if !on, phase == .speaking(to: side) {
            speakTask?.cancel()
            speakTask = nil
            audio.stopPlayback()
            phase = .ready
        }
    }

    /// Stops the speech in progress.
    public func stopSpeaking() {
        guard case .speaking = phase else { return }
        speakTask?.cancel()
        speakTask = nil
        audio.stopPlayback()
        phase = .ready
    }

    /// Speaks the last translation shown on `side` again.
    public func replay(_ side: LiveSpeaker) {
        guard canReplay(side), let last else { return }
        speak(last, to: side)
    }

    private func speak(_ e: Exchange, to listener: LiveSpeaker) {
        guard let voice = voice(for: listener) else {
            phase = .ready
            return
        }
        speakTask?.cancel()
        audio.stopPlayback()
        phase = .speaking(to: listener)
        let cached = lastSpeech.flatMap { $0.exchange == e ? $0 : nil }
        let live = self.live
        let audio = self.audio
        let register: Register? = e.speaker == .owner ? e.register : nil
        speakTask = Task { [weak self] in
            do {
                let stream: SpeechStream
                if let cached {
                    stream = SpeechStream(
                        sampleRate: cached.rate,
                        chunks: AsyncThrowingStream { c in
                            c.yield(cached.pcm)
                            c.finish()
                        })
                } else {
                    stream = try await live.liveSpeech(
                        LiveSpeechRequest(text: e.translation, lang: e.targetLang, voice: voice, register: register))
                }
                let pcm = try await audio.play(stream)
                guard let self, !Task.isCancelled else { return }
                if cached == nil, self.last == e { self.lastSpeech = (e, stream.sampleRate, pcm) }
                if self.phase == .speaking(to: listener) { self.phase = .ready }
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                self.speechError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if self.phase == .speaking(to: listener) { self.phase = .ready }
            }
        }
    }

    /// Waits for the speech in progress (tests).
    public func waitForSpeech() async {
        await speakTask?.value
    }
}
