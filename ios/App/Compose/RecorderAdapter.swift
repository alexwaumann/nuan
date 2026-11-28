import AVFoundation
import Observation
import TranslateMedia
import TranslateUI

/// TranslateMedia's `AudioRecorder` behind TranslateUI's `RecorderControlling`, with the
/// microphone permission flow. Recordings go straight into `directory` (the Inbox), so creating
/// the message takes the file over without a copy.
@MainActor
@Observable
final class RecorderAdapter: RecorderControlling {
    static let deniedMessage = "Microphone access is off. Turn it on in Settings > Between > Microphone."

    private let recorder = AudioRecorder()
    private let directory: URL
    /// The user said no to the microphone (now or earlier).
    private(set) var permissionDenied = false

    init(directory: URL) {
        self.directory = directory
    }

    var phase: RecorderPhase {
        switch recorder.state {
        case .idle: .idle
        case .recording: .recording
        case .paused: .paused
        case .finished(let url, let seconds, let limit): .finished(fileURL: url, durationSeconds: seconds, reachedLimit: limit)
        case .failed(let message): .failed(message: message)
        }
    }

    var elapsed: TimeInterval { recorder.elapsed }
    var level: Float { recorder.level }
    var maxDuration: TimeInterval { recorder.maxDuration }

    func start() async throws {
        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            permissionDenied = true
            throw RecorderAdapterError(message: Self.deniedMessage)
        case .undetermined:
            guard await AudioRecorder.requestPermission() else {
                permissionDenied = true
                throw RecorderAdapterError(message: Self.deniedMessage)
            }
        default:
            break
        }
        permissionDenied = false
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "recording-\(UUID().uuidString.prefix(8)).m4a")
        try recorder.start(to: url)
    }

    func pause() { recorder.pause() }
    func resume() { recorder.resume() }
    func stop() { recorder.stop() }
    func discard() { recorder.discard() }
    func reset() { recorder.reset() }
}

struct RecorderAdapterError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}
