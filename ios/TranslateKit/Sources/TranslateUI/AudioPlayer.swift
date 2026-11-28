import AVFoundation
import Observation
import SwiftUI

// MARK: - Engine

/// The bit of an audio player the model drives. `AVAudioPlayer` in the app; a fake in tests.
@MainActor
public protocol AudioPlaybackEngine: AnyObject {
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get set }
    var isPlaying: Bool { get }
    /// Called when playback reaches the end.
    var onFinish: (() -> Void)? { get set }
    func play() -> Bool
    func pause()
    func stop()
}

/// Opens an engine for a file; throws when the file cannot be played.
public typealias AudioEngineFactory = @MainActor (URL) throws -> any AudioPlaybackEngine

/// `AVAudioPlayer` from a local file.
@MainActor
final class AVAudioFileEngine: NSObject, AudioPlaybackEngine, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    var onFinish: (() -> Void)?

    init(url: URL) throws {
        player = try AVAudioPlayer(contentsOf: url)
        super.init()
        player.delegate = self
        player.prepareToPlay()
    }

    var duration: TimeInterval { player.duration }
    var currentTime: TimeInterval {
        get { player.currentTime }
        set { player.currentTime = newValue }
    }
    var isPlaying: Bool { player.isPlaying }

    func play() -> Bool {
        #if os(iOS)
            // Play through the speaker even with the silent switch on, like other voice-message apps.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        return player.play()
    }

    func pause() { player.pause() }
    func stop() { player.stop() }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.onFinish?() }
    }
}

// MARK: - Coordinator

/// Makes sure only one player plays at a time: starting one pauses whichever was playing.
@MainActor
public final class AudioPlaybackCoordinator {
    public static let shared = AudioPlaybackCoordinator()

    private weak var current: AudioPlayerModel?

    public init() {}

    /// The model now playing, if any.
    public var nowPlaying: AudioPlayerModel? { current }

    func willPlay(_ model: AudioPlayerModel) {
        if let current, current !== model { current.pause() }
        current = model
    }

    func didStop(_ model: AudioPlayerModel) {
        if current === model { current = nil }
    }
}

// MARK: - Model

/// Play/pause, scrubbing and time for one audio file.
@MainActor
@Observable
public final class AudioPlayerModel {
    public enum Phase: Sendable, Equatable {
        /// Not opened yet (opens lazily on first play, or eagerly with `load()`).
        case idle
        case ready
        case playing
        case paused
        case failed(String)
    }

    /// When the file exists but cannot be decoded (e.g. Ogg/Opus voice notes on iOS).
    public static let unplayableMessage = "Playback isn't available for this format."
    /// When the file is gone (deleted by the retention setting).
    public static let missingMessage = "This audio is no longer on this iPhone."

    public let url: URL
    public private(set) var phase: Phase = .idle
    public private(set) var duration: TimeInterval = 0
    /// Playback position; while scrubbing, the scrubber's position.
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var isScrubbing = false

    @ObservationIgnored private var engine: (any AudioPlaybackEngine)?
    @ObservationIgnored private let makeEngine: AudioEngineFactory
    @ObservationIgnored private let coordinator: AudioPlaybackCoordinator
    @ObservationIgnored private var ticker: Task<Void, Never>?

    public init(
        url: URL,
        coordinator: AudioPlaybackCoordinator = .shared,
        makeEngine: AudioEngineFactory? = nil
    ) {
        self.url = url
        self.coordinator = coordinator
        self.makeEngine = makeEngine ?? { try AVAudioFileEngine(url: $0) }
    }

    public var isPlaying: Bool { phase == .playing }

    public var errorMessage: String? {
        if case .failed(let m) = phase { return m }
        return nil
    }

    /// 0...1 for a progress display.
    public var fraction: Double { duration > 0 ? min(1, max(0, currentTime / duration)) : 0 }

    /// Opens the file to learn its duration. Safe to call more than once.
    @discardableResult
    public func load() -> Bool {
        if engine != nil { return true }
        if case .failed = phase { return false }
        guard FileManager.default.fileExists(atPath: url.path) else {
            phase = .failed(Self.missingMessage)
            return false
        }
        do {
            let e = try makeEngine(url)
            e.onFinish = { [weak self] in self?.finished() }
            engine = e
            duration = e.duration
            phase = .ready
            return true
        } catch {
            phase = .failed(Self.unplayableMessage)
            return false
        }
    }

    public func togglePlayback() {
        isPlaying ? pause() : play()
    }

    public func play() {
        guard load(), let engine else { return }
        coordinator.willPlay(self)
        if duration > 0 && engine.currentTime >= duration - 0.05 { engine.currentTime = 0 }
        guard engine.play() else {
            phase = .failed(Self.unplayableMessage)
            coordinator.didStop(self)
            return
        }
        phase = .playing
        startTicking()
    }

    public func pause() {
        guard phase == .playing, let engine else { return }
        engine.pause()
        currentTime = engine.currentTime
        phase = .paused
        stopTicking()
        coordinator.didStop(self)
    }

    /// Stops and rewinds (used when the view disappears).
    public func stop() {
        stopTicking()
        guard let engine else { return }
        engine.stop()
        engine.currentTime = 0
        currentTime = 0
        if phase == .playing || phase == .paused { phase = .ready }
        coordinator.didStop(self)
    }

    /// Scrubber dragging: the shown time follows the finger; the engine seeks on release.
    public func beginScrubbing() {
        isScrubbing = true
    }

    public func scrub(to time: TimeInterval) {
        currentTime = min(max(0, time), duration)
    }

    public func endScrubbing() {
        isScrubbing = false
        seek(to: currentTime)
    }

    public func seek(to time: TimeInterval) {
        guard load(), let engine else { return }
        let t = min(max(0, time), duration)
        engine.currentTime = t
        currentTime = t
        if phase == .ready && t > 0 { phase = .paused }
    }

    /// Moves by `delta` seconds (VoiceOver adjustable action).
    public func skip(by delta: TimeInterval) {
        seek(to: currentTime + delta)
    }

    /// Reads the engine's position (the ticker calls this while playing).
    public func refresh() {
        guard let engine, !isScrubbing else { return }
        currentTime = engine.currentTime
    }

    private func finished() {
        stopTicking()
        engine?.currentTime = 0
        currentTime = duration
        phase = .paused
        coordinator.didStop(self)
    }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }

    // MARK: Test hooks

    /// Simulates the engine reaching the end (tests).
    func simulateFinish() { finished() }
}

// MARK: - View

/// A compact player: play/pause, scrubber, elapsed and total time. Stops when it disappears; only
/// one player in the process plays at a time.
/// The model lives in `@State`; give the view `.id(url)` where the URL can change in place.
public struct AudioPlayerView: View {
    @State private var model: AudioPlayerModel
    private let title: String
    private let autoplay: Bool

    /// - Parameters:
    ///   - url: A local audio file.
    ///   - title: What VoiceOver calls the player ("Audio", "Original voice message").
    ///   - autoplay: Starts playing on appear (voice auditions).
    public init(url: URL, title: String = "Audio", autoplay: Bool = false) {
        _model = State(initialValue: AudioPlayerModel(url: url))
        self.title = title
        self.autoplay = autoplay
    }

    /// For previews and tests: a player over an existing model.
    public init(model: AudioPlayerModel, title: String = "Audio") {
        _model = State(initialValue: model)
        self.title = title
        self.autoplay = false
    }

    public var body: some View {
        Group {
            if let message = model.errorMessage {
                Label(message, systemImage: "speaker.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                controls
            }
        }
        .onAppear {
            model.load()
            if autoplay { model.play() }
        }
        .onDisappear { model.stop() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(action: model.togglePlayback) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")

            VStack(alignment: .leading, spacing: 2) {
                Slider(
                    value: Binding(get: { model.currentTime }, set: { model.scrub(to: $0) }),
                    in: 0...max(model.duration, 0.1)
                ) { editing in
                    editing ? model.beginScrubbing() : model.endScrubbing()
                }
                .accessibilityHidden(true)
                HStack {
                    Text(UIFormat.clock(model.currentTime))
                    Spacer()
                    Text(UIFormat.clock(model.duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue("\(UIFormat.spokenDuration(model.currentTime)) of \(UIFormat.spokenDuration(model.duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.skip(by: 5)
            case .decrement: model.skip(by: -5)
            @unknown default: break
            }
        }
    }
}

#Preview("Player") {
    VStack(spacing: 24) {
        AudioPlayerView(url: URL(fileURLWithPath: "/nonexistent.m4a"))
        AudioPlayerView(model: PreviewAudio.model(duration: 14, at: 5, playing: false))
        AudioPlayerView(model: PreviewAudio.model(duration: 75, at: 31, playing: true))
    }
    .padding()
}

/// A silent fake engine so previews and snapshots show a player in any state.
@MainActor
public enum PreviewAudio {
    final class FakeEngine: AudioPlaybackEngine {
        var duration: TimeInterval
        var currentTime: TimeInterval = 0
        var isPlaying = false
        var onFinish: (() -> Void)?
        init(duration: TimeInterval) { self.duration = duration }
        func play() -> Bool { isPlaying = true; return true }
        func pause() { isPlaying = false }
        func stop() { isPlaying = false }
    }

    /// A model for a file of `duration` seconds positioned at `at`, optionally showing as playing.
    public static func model(duration: TimeInterval, at time: TimeInterval = 0, playing: Bool = false) -> AudioPlayerModel {
        // Any existing file passes the existence check; the fake engine never reads it.
        let m = AudioPlayerModel(url: URL(fileURLWithPath: NSTemporaryDirectory()), coordinator: AudioPlaybackCoordinator()) { _ in
            FakeEngine(duration: duration)
        }
        m.load()
        m.seek(to: time)
        if playing { m.play() }
        return m
    }
}
