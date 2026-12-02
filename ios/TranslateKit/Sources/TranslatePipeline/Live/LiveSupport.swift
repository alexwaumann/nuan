import Foundation
import Synchronization
import TranslateCore
import TranslateMedia
import TranslateServerClient
import TranslateStore

/// Saves live turns: the recording moves into the media store (`MediaKind.liveAudio`) and the turn
/// is written with it, creating the conversation with its first turn.
public struct LiveTurnStore: Sendable {
    public let database: AppDatabase
    public let media: MediaStore

    public init(database: AppDatabase, media: MediaStore) {
        self.database = database
        self.media = media
    }

    /// Takes the recording over (moved, or deleted when the turn cannot be saved).
    @discardableResult
    public func save(_ turn: NewLiveTurn, recording: LiveRecording?, in conversation: NewLiveConversation) throws -> LiveTurn {
        var turn = turn
        var allocation: MediaStore.Allocation?
        if let recording {
            let ext = recording.url.pathExtension.lowercased()
            let a = media.allocate(.liveAudio, ext: ext.isEmpty ? "m4a" : ext)
            do {
                try FileManager.default.createDirectory(at: a.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: recording.url, to: a.url)
                try media.register(a, messageId: nil)
                allocation = a
                turn.audioMediaId = a.id
                turn.audioSeconds = recording.seconds
            } catch {
                // The text matters more than the recording: save the turn without it.
                try? FileManager.default.removeItem(at: recording.url)
                try? FileManager.default.removeItem(at: a.url)
            }
        }
        do {
            return try database.live.addTurn(turn, to: conversation)
        } catch {
            if let allocation { try? media.delete(ids: [allocation.id]) }
            throw error
        }
    }

    /// Deletes a conversation with its turns and recordings.
    public func delete(_ conversationId: String) throws {
        try media.delete(ids: try database.live.delete(conversationId))
    }
}

/// Picks the voices that speak each side's words from the server's catalog: only ElevenLabs
/// voices (live speech uses eleven_v4_turbo). The owner's words get a voice granted to this
/// iPhone first (usually the owner's own), else a catalog voice that sounds like the owner's
/// gender; the other person's words a catalog voice that sounds like theirs. The two differ when
/// the catalog allows it.
public enum LiveVoices {
    public static func candidates(_ catalog: VoiceCatalogResponse?) -> [ServerVoice] {
        (catalog?.voices ?? []).filter { $0.provider == .elevenlabs }
    }

    public static func defaults(
        catalog: VoiceCatalogResponse?, ownerGender: SpeakerGender, otherGender: SpeakerGender
    ) -> (ownerWords: ServerVoice?, otherWords: ServerVoice?) {
        let voices = candidates(catalog)
        let shared = voices.filter { !$0.granted }
        func sounding(_ g: SpeakerGender, in list: [ServerVoice], avoiding: ServerVoice? = nil) -> ServerVoice? {
            let pool = list.filter { $0 != avoiding }
            if g != .neutral, let match = pool.first(where: { $0.sound == g.rawValue }) { return match }
            return pool.first ?? list.first
        }
        let owner = voices.first(where: \.granted) ?? sounding(ownerGender, in: shared)
        let other = sounding(otherGender, in: shared, avoiding: owner)
        return (owner, other)
    }

    /// The voice a stored choice names, if the catalog still offers it; else the default.
    public static func resolve(id: String?, default fallback: ServerVoice?, catalog: VoiceCatalogResponse?) -> ServerVoice? {
        if let id, let v = candidates(catalog).first(where: { $0.voiceId == id }) { return v }
        return fallback
    }
}

/// Canned live answers and a short tone for speech: tests, previews and `-UseFakeProviders`.
public final class FakeLive: LiveInterpreting {
    private struct State {
        var turns: [LiveTurnRequest] = []
        var speeches: [LiveSpeechRequest] = []
        var answers: [LiveTurnResponse?] = []
        var turnError: (any Error)?
        var speechError: (any Error)?
        var holdTurns = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())
    let delay: Duration?
    /// Seconds of speech each `liveSpeech` streams.
    let speechSeconds: Double

    public init(delay: Duration? = nil, speechSeconds: Double = 0.3) {
        self.delay = delay
        self.speechSeconds = speechSeconds
    }

    public var turns: [LiveTurnRequest] { state.withLock { $0.turns } }
    public var speeches: [LiveSpeechRequest] { state.withLock { $0.speeches } }

    /// The next turns answer with these (nil: nothing heard), then the canned answers.
    public func script(_ answers: LiveTurnResponse?...) { state.withLock { $0.answers += answers } }
    public func failTurns(_ error: (any Error)?) { state.withLock { $0.turnError = error } }
    public func failSpeech(_ error: (any Error)?) { state.withLock { $0.speechError = error } }

    /// Turns wait until `releaseTurns()`.
    public func holdTurns() { state.withLock { $0.holdTurns = true } }
    public func releaseTurns() {
        let w = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.holdTurns = false
            defer { s.waiters = [] }
            return s.waiters
        }
        for c in w { c.resume() }
    }

    public func liveTurn(_ request: LiveTurnRequest) async throws -> LiveTurnResponse {
        let (scripted, hasScript, error, hold) = state.withLock { s -> (LiveTurnResponse?, Bool, (any Error)?, Bool) in
            s.turns.append(request)
            guard !s.answers.isEmpty else { return (nil, false, s.turnError, s.holdTurns) }
            return (s.answers.removeFirst(), true, s.turnError, s.holdTurns)
        }
        if hold {
            await withCheckedContinuation { c in
                let still = state.withLock { s -> Bool in
                    guard s.holdTurns else { return false }
                    s.waiters.append(c)
                    return true
                }
                if !still { c.resume() }
            }
        }
        if let delay { try await Task.sleep(for: delay) }
        try Task.checkCancellation()
        if let error { throw error }
        if hasScript {
            return scripted
                ?? LiveTurnResponse(
                    heard: false, transcript: "", translation: "", sourceLang: request.speaker == .owner ? request.owner.lang : request.other.lang,
                    targetLang: request.speaker == .owner ? request.other.lang : request.owner.lang)
        }
        return request.speaker == .owner
            ? LiveTurnResponse(
                heard: true, transcript: "Shall we get something to eat?", translation: "ไปหาอะไรกินกันไหม",
                sourceLang: request.owner.lang, targetLang: request.other.lang)
            : LiveTurnResponse(
                heard: true, transcript: "ดีเลย หิวมากแล้ว", translation: "Good idea, I'm really hungry.",
                sourceLang: request.other.lang, targetLang: request.owner.lang)
    }

    public func liveSpeech(_ request: LiveSpeechRequest) async throws -> SpeechStream {
        let error = state.withLock { s -> (any Error)? in
            s.speeches.append(request)
            return s.speechError
        }
        if let error { throw error }
        let rate = 24_000
        let frames = Int(speechSeconds * Double(rate))
        var pcm = Data(capacity: frames * 2)
        for i in 0..<frames {
            let v = Int16(clamping: Int(0.2 * 32_767 * sin(2 * Double.pi * 330 * Double(i) / Double(rate))))
            withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
        }
        let piece = 4_800
        let chunks = stride(from: 0, to: pcm.count, by: piece).map { pcm.subdata(in: $0..<min($0 + piece, pcm.count)) }
        return SpeechStream(
            sampleRate: rate,
            chunks: AsyncThrowingStream { c in
                for chunk in chunks { c.yield(chunk) }
                c.finish()
            })
    }
}
