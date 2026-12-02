import AVFoundation
import Foundation
import Synchronization
import TranslateCore

/// The rate live speech arrives at (the server streams 24 kHz PCM).
enum ElevenLabsRate {
    static let pcm = 24_000
}

/// A recorded live turn: an AAC .m4a file the caller now owns.
public struct LiveRecording: Sendable, Equatable {
    public var url: URL
    public var seconds: Double

    public init(url: URL, seconds: Double) {
        self.url = url
        self.seconds = seconds
    }
}

/// The audio of a live conversation: hold-to-talk recording and streamed playback, never both at
/// once. `LiveAudioEngine` is the real one; tests use a fake.
@MainActor
public protocol LiveAudioIO: AnyObject {
    /// Sets up the audio session for the conversation. Call when it starts and again after an
    /// interruption.
    func activate() throws
    /// Stops everything and gives the audio session back.
    func deactivate()
    /// Stops any playback and starts recording a turn (at most `LiveLimits.maxTurnSeconds`).
    func startRecording() throws
    /// Stops recording; nil when nothing was being recorded.
    func stopRecording() async -> LiveRecording?
    /// Stops recording and deletes the file.
    func cancelRecording()
    /// Plays 16-bit mono PCM as it arrives and returns all of it once it has been heard.
    /// Cancelling the calling task stops the sound at once (and throws `CancellationError`).
    func play(_ stream: SpeechStream) async throws -> Data
    /// Stops the sound at once.
    func stopPlayback()
    /// Input level while recording, 0...1.
    var level: Float { get }
    /// Called when the system takes the audio away (a phone call, Siri, an alarm) or resets it.
    var onInterruption: (@MainActor () -> Void)? { get set }
}

/// The real audio, chosen after checking Apple's documentation:
///
/// - One `AVAudioSession` for the whole conversation: `.playAndRecord` (recording and playback
///   without switching categories, which is what causes pops and gaps), mode `.default`, option
///   `.defaultToSpeaker` so playback comes from the loudspeaker rather than the earpiece while the
///   phone lies on the table. Not `.voiceChat`: without voice processing it only lowers the
///   playback level, and echo cancellation is not needed because the phone never records while it
///   speaks. No Bluetooth options: the phone is shared, so its own speaker and microphone are used.
/// - Recording: `AVAudioRecorder` straight to AAC .m4a (24 kHz mono, as the app's other recordings),
///   prepared ahead of each turn so pressing the button starts it at once. The microphone is open
///   only while a button is held.
/// - Playback: an `AVAudioEngine` with one `AVAudioPlayerNode` and no input node (so it never opens
///   the microphone). It runs for the whole conversation; streamed PCM is scheduled as it arrives
///   after a short head start, so speech starts before it is complete.
/// - Interruptions, media-services resets and engine configuration changes stop the turn and are
///   reported; the engine is restarted (or rebuilt) on the next playback.
@MainActor
public final class LiveAudioEngine: LiveAudioIO {
    /// Audio buffered before playback starts, in seconds: absorbs network jitter.
    public static let headStart: Double = 0.15

    public private(set) var level: Float = 0
    public var onInterruption: (@MainActor () -> Void)?

    private let directory: URL
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var playerRate: Double = 0
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var prepared: (recorder: AVAudioRecorder, url: URL)?
    private var meterTask: Task<Void, Never>?
    private var observers: [any NSObjectProtocol] = []
    private var playback: PlaybackTracker?

    /// - Parameter directory: where recordings are written (the app's Tmp folder).
    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Session

    public func activate() throws {
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        #endif
        if observers.isEmpty { observe() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        prepareNextRecorder()
        try startEngine()
    }

    public func deactivate() {
        cancelRecording()
        stopPlayback()
        engine.stop()
        if let p = prepared {
            p.recorder.deleteRecording()
            prepared = nil
        }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func observe() {
        let center = NotificationCenter.default
        #if os(iOS)
            observers.append(
                center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
                    let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
                    MainActor.assumeIsolated { self.interrupted() }
                })
            observers.append(
                center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        self.rebuildEngine()
                        self.interrupted()
                    }
                })
        #endif
        observers.append(
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { _ in
                // The engine stopped itself (route or format change); playback restarts it.
                MainActor.assumeIsolated { self.stopPlayback() }
            })
    }

    private func interrupted() {
        cancelRecording()
        stopPlayback()
        onInterruption?()
    }

    // MARK: Recording

    private func newRecordingURL() -> URL {
        directory.appending(path: "live-\(UUID().uuidString.prefix(12)).m4a")
    }

    private func prepareNextRecorder() {
        guard prepared == nil else { return }
        let url = newRecordingURL()
        guard let r = try? AVAudioRecorder(url: url, settings: AudioRecorder.settings) else { return }
        r.isMeteringEnabled = true
        r.prepareToRecord()
        prepared = (r, url)
    }

    public func startRecording() throws {
        stopPlayback()
        cancelRecording()
        let next: (recorder: AVAudioRecorder, url: URL)
        if let p = prepared {
            next = p
            prepared = nil
        } else {
            let url = newRecordingURL()
            do {
                let r = try AVAudioRecorder(url: url, settings: AudioRecorder.settings)
                r.isMeteringEnabled = true
                next = (r, url)
            } catch {
                throw MediaError("Could not start the microphone: \(error.localizedDescription)")
            }
        }
        guard next.recorder.record(forDuration: LiveLimits.maxTurnSeconds) else {
            next.recorder.deleteRecording()
            throw MediaError("Could not start the microphone.")
        }
        recorder = next.recorder
        recordingURL = next.url
        level = 0
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let r = self.recorder else { return }
                r.updateMeters()
                self.level = AudioRecorder.normalizedLevel(r.averagePower(forChannel: 0))
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    public func stopRecording() async -> LiveRecording? {
        guard let r = recorder, let url = recordingURL else { return nil }
        let seconds = r.currentTime
        meterTask?.cancel()
        meterTask = nil
        r.stop()
        recorder = nil
        recordingURL = nil
        level = 0
        prepareNextRecorder()
        // `record(forDuration:)` may have ended it already; the file is complete once stopped.
        let duration = max(seconds, (try? AVAudioPlayer(contentsOf: url).duration) ?? 0)
        return LiveRecording(url: url, seconds: duration)
    }

    public func cancelRecording() {
        meterTask?.cancel()
        meterTask = nil
        if let r = recorder {
            r.stop()
            r.deleteRecording()
        }
        if let url = recordingURL { try? FileManager.default.removeItem(at: url) }
        recorder = nil
        recordingURL = nil
        level = 0
    }

    // MARK: Playback

    /// Starts the engine; the player is connected first (an engine with no output node raises an
    /// Objective-C exception on start rather than throwing).
    private func startEngine() throws {
        if playerRate == 0 { _ = connectPlayer(rate: Double(ElevenLabsRate.pcm)) }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func rebuildEngine() {
        playback?.stop()
        engine.stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        playerRate = 0
    }

    private func connectPlayer(rate: Double) -> AVAudioFormat {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        if playerRate != rate {
            if player.engine == nil { engine.attach(player) }
            engine.connect(player, to: engine.mainMixerNode, format: format)
            playerRate = rate
        }
        return format
    }

    public func play(_ stream: SpeechStream) async throws -> Data {
        stopPlayback()
        let format = connectPlayer(rate: Double(stream.sampleRate))
        try startEngine()
        let tracker = PlaybackTracker(player: player)
        playback = tracker
        let player = self.player
        let headStartBytes = Int(Self.headStart * Double(stream.sampleRate)) * 2
        var all = Data()
        var started = false
        do {
            try await withTaskCancellationHandler {
                for try await chunk in stream.chunks {
                    try Task.checkCancellation()
                    guard let buffer = Self.buffer(chunk, format: format) else { continue }
                    all.append(chunk)
                    tracker.schedule(buffer)
                    if !started, all.count >= headStartBytes {
                        player.play()
                        started = true
                    }
                }
                try Task.checkCancellation()
                if !started, !all.isEmpty { player.play() }
                await tracker.finished()
                try Task.checkCancellation()
            } onCancel: {
                tracker.stop()
            }
        } catch {
            tracker.stop()
            if playback === tracker { playback = nil }
            throw error
        }
        if playback === tracker { playback = nil }
        return all
    }

    public func stopPlayback() {
        playback?.stop()
        playback = nil
    }

    /// 16-bit little-endian PCM as a float buffer.
    static func buffer(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        let out = buffer.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            for i in 0..<frames {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(sample) / 32_768
            }
        }
        return buffer
    }
}

/// Counts the buffers scheduled on a player and wakes the waiter once all were heard (or the
/// player stopped). Completion handlers run on an audio thread.
final class PlaybackTracker: @unchecked Sendable {
    private struct State {
        var pending = 0
        var waiter: CheckedContinuation<Void, Never>?
        var stopped = false
    }

    private let state = Mutex(State())
    private let player: AVAudioPlayerNode

    init(player: AVAudioPlayerNode) {
        self.player = player
    }

    func schedule(_ buffer: AVAudioPCMBuffer) {
        let stopped = state.withLock { s -> Bool in
            if !s.stopped { s.pending += 1 }
            return s.stopped
        }
        guard !stopped else { return }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.done()
        }
    }

    private func done() {
        let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
            s.pending = max(0, s.pending - 1)
            guard s.pending == 0 else { return nil }
            defer { s.waiter = nil }
            return s.waiter
        }
        waiter?.resume()
    }

    /// Returns once every scheduled buffer has been played (or the player stopped).
    func finished() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                if s.pending == 0 || s.stopped { return true }
                s.waiter = c
                return false
            }
            if now { c.resume() }
        }
    }

    /// Silences the player now; the waiter returns.
    func stop() {
        let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
            s.stopped = true
            s.pending = 0
            defer { s.waiter = nil }
            return s.waiter
        }
        player.stop()
        waiter?.resume()
    }
}
