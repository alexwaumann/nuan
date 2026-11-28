import AVFoundation
import Foundation
import Observation
import TranslateCore

/// Voice recorder: AAC mono 24 kHz 48 kbps .m4a, capped at 10 minutes, with level metering.
/// Observe `state`, `elapsed` and `level` from SwiftUI.
@MainActor
@Observable
public final class AudioRecorder {
    public enum State: Sendable, Equatable {
        case idle
        case recording
        case paused
        /// Stopped by `stop()` or by reaching the cap; the file is at `fileURL`.
        case finished(fileURL: URL, durationSeconds: Double, reachedLimit: Bool)
        case failed(message: String)
    }

    /// Recorder settings for `AVAudioRecorder`.
    public static let settings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: AudioExtractor.sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: AudioExtractor.bitRate,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]

    public let maxDuration: TimeInterval
    public private(set) var state: State = .idle
    /// Seconds recorded so far.
    public private(set) var elapsed: TimeInterval = 0
    /// Average input level, 0 (silence, -60 dB or lower) ... 1 (0 dBFS), for a level meter.
    public private(set) var level: Float = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var delegate: Delegate?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var fileURL: URL?

    public init(maxDuration: TimeInterval = MediaLimits.maxRecordingSeconds) {
        self.maxDuration = maxDuration
    }

    /// Asks for microphone access (iOS). Always true on macOS test hosts.
    public static func requestPermission() async -> Bool {
        #if os(iOS)
            await AVAudioApplication.requestRecordPermission()
        #else
            true
        #endif
    }

    /// Starts recording into `url` (.m4a, replaced if present).
    public func start(to url: URL) throws {
        guard recorder == nil else { throw MediaError("Already recording.") }
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
            } catch {
                throw MediaError("Could not start the microphone: \(error.localizedDescription)")
            }
        #endif
        try? FileManager.default.removeItem(at: url)
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: Self.settings)
        } catch {
            deactivateSession()
            throw MediaError("Could not start the microphone: \(error.localizedDescription)")
        }
        let delegate = Delegate { [weak self] success in
            Task { @MainActor in self?.didFinish(success: success) }
        }
        recorder.delegate = delegate
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: maxDuration) else {
            deactivateSession()
            throw MediaError("Could not start the microphone.")
        }
        self.recorder = recorder
        self.delegate = delegate
        fileURL = url
        elapsed = 0
        level = 0
        state = .recording
        startMetering()
    }

    public func pause() {
        guard state == .recording, let recorder else { return }
        recorder.pause()
        state = .paused
        level = 0
    }

    public func resume() {
        guard state == .paused, let recorder else { return }
        // `record()` continues the file; the `forDuration` cap set at start still applies.
        guard recorder.record() else {
            state = .failed(message: "Could not resume recording.")
            return
        }
        state = .recording
    }

    /// Stops and keeps the file; `state` becomes `.finished`.
    public func stop() {
        guard let recorder, state == .recording || state == .paused else { return }
        elapsed = recorder.currentTime > 0 ? recorder.currentTime : elapsed
        recorder.stop()  // the delegate reports the result
    }

    /// Stops and deletes the file; back to `.idle`.
    public func discard() {
        meterTask?.cancel()
        meterTask = nil
        if let recorder {
            recorder.delegate = nil
            recorder.stop()
            recorder.deleteRecording()
        }
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        recorder = nil
        delegate = nil
        fileURL = nil
        elapsed = 0
        level = 0
        state = .idle
        deactivateSession()
    }

    /// Forget a finished/failed recording without deleting the file (the caller owns it now).
    public func reset() {
        guard recorder == nil else { return }
        state = .idle
        elapsed = 0
        level = 0
    }

    /// Maps dBFS (-160...0) to 0...1 with a -60 dB floor.
    public static func normalizedLevel(_ decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 60) / 60))
    }

    private func startMetering() {
        meterTask?.cancel()
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let recorder = self.recorder else { return }
                if self.state == .recording {
                    recorder.updateMeters()
                    self.level = Self.normalizedLevel(recorder.averagePower(forChannel: 0))
                    self.elapsed = recorder.currentTime
                    // `record(forDuration:)` enforces the cap; this also covers time after pause/resume.
                    if recorder.currentTime >= self.maxDuration { self.stop() }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func didFinish(success: Bool) {
        guard let recorder, let fileURL else { return }
        meterTask?.cancel()
        meterTask = nil
        let duration = max(elapsed, (try? AVAudioPlayer(contentsOf: fileURL).duration) ?? 0)
        let reachedLimit = duration >= maxDuration - 0.5
        recorder.delegate = nil
        self.recorder = nil
        delegate = nil
        self.fileURL = nil
        level = 0
        elapsed = duration
        deactivateSession()
        state =
            success
            ? .finished(fileURL: fileURL, durationSeconds: duration, reachedLimit: reachedLimit)
            : .failed(message: "The recording could not be saved.")
    }

    private func deactivateSession() {
        #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private final class Delegate: NSObject, AVAudioRecorderDelegate, @unchecked Sendable {
        let onFinish: @Sendable (Bool) -> Void
        init(onFinish: @escaping @Sendable (Bool) -> Void) { self.onFinish = onFinish }
        func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
            onFinish(flag)
        }
        func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
            onFinish(false)
        }
    }
}
