import Observation
import SwiftUI

// MARK: - Recorder protocol

/// Where a recorder is (mirrors TranslateMedia `AudioRecorder.State`).
public enum RecorderPhase: Sendable, Equatable {
    case idle
    case recording
    case paused
    /// Stopped by `stop()` or by reaching the cap; the file is at `fileURL` and now belongs to the caller.
    case finished(fileURL: URL, durationSeconds: Double, reachedLimit: Bool)
    case failed(message: String)
}

/// What `RecorderView` drives. The app adapts TranslateMedia's `AudioRecorder` to it; previews use
/// `PreviewRecorder`. Conformers are `@Observable` so the view follows `phase`, `elapsed` and `level`.
@MainActor
public protocol RecorderControlling: AnyObject, Observable {
    var phase: RecorderPhase { get }
    /// Seconds recorded so far.
    var elapsed: TimeInterval { get }
    /// Input level 0...1 for the meter.
    var level: Float { get }
    /// The cap (10 minutes); the recorder stops itself there and reports `.finished`.
    var maxDuration: TimeInterval { get }
    /// Asks for the microphone if needed and starts. Throws with a message the user can act on.
    func start() async throws
    func pause()
    func resume()
    /// Stops and keeps the file (`phase` becomes `.finished`).
    func stop()
    /// Stops and deletes the file (`phase` becomes `.idle`).
    func discard()
    /// Back to `.idle` after a finished or failed recording, keeping the file.
    func reset()
}

/// The last few seconds of input level, newest last, for the meter.
public struct LevelHistory: Sendable, Equatable {
    public let capacity: Int
    public private(set) var samples: [Float]

    public init(capacity: Int = 32) {
        self.capacity = max(1, capacity)
        samples = Array(repeating: 0, count: self.capacity)
    }

    /// Adds a level, clamped to 0...1, dropping the oldest.
    public mutating func append(_ level: Float) {
        let v = level.isFinite ? min(1, max(0, level)) : 0
        samples.removeFirst()
        samples.append(v)
    }

    public mutating func clear() {
        samples = Array(repeating: 0, count: capacity)
    }
}

// MARK: - View

/// Record / pause / stop / discard with a level meter and the time against the cap (web
/// Recorder.tsx). When a recording finishes, `onRecorded` gets the file and its length and the
/// recorder is reset.
public struct RecorderView: View {
    private let recorder: any RecorderControlling
    private let disabled: Bool
    private let onRecorded: (URL, TimeInterval) -> Void

    @State private var starting = false
    @State private var startError: String?
    @State private var history = LevelHistory()

    public init(recorder: any RecorderControlling, disabled: Bool = false, onRecorded: @escaping (URL, TimeInterval) -> Void) {
        self.recorder = recorder
        self.disabled = disabled
        self.onRecorded = onRecorded
    }

    public var body: some View {
        Group {
            switch recorder.phase {
            case .recording, .paused:
                active
            case .idle, .finished, .failed:
                idle
            }
        }
        .onChange(of: recorder.phase, initial: true) { _, phase in
            if case .finished(let url, let seconds, _) = phase {
                history.clear()
                recorder.reset()
                onRecorded(url, seconds)
            }
        }
        .onChange(of: recorder.level) { _, level in
            if recorder.phase == .recording { history.append(level) }
        }
    }

    private var errorMessage: String? {
        if let startError { return startError }
        if case .failed(let message) = recorder.phase { return message }
        return nil
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await start() }
            } label: {
                Label(starting ? "Allow the microphone…" : "Record", systemImage: "mic.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(disabled || starting)
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    private var active: some View {
        let paused = recorder.phase == .paused
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: paused ? "pause.circle.fill" : "circle.fill")
                    .foregroundStyle(paused ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.recording))
                    .imageScale(.small)
                    .symbolEffect(.pulse, isActive: !paused)
                    .accessibilityHidden(true)
                AdaptiveStack(spacing: 10) {
                    Text(RecorderView.timeText(elapsed: recorder.elapsed, cap: recorder.maxDuration))
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .fixedSize()
                        .accessibilityLabel(UIFormat.spokenDuration(recorder.elapsed))
                    Text(paused ? "Paused" : "Recording…")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            LevelMeter(samples: history.samples, active: !paused)
                .frame(height: 32)
                .accessibilityHidden(true)
            ProgressView(value: min(recorder.elapsed, recorder.maxDuration), total: max(recorder.maxDuration, 1))
                .tint(paused ? .secondary : Palette.recording)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Button(role: .destructive) {
                    history.clear()
                    recorder.discard()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Discard recording")

                Button {
                    paused ? recorder.resume() : recorder.pause()
                } label: {
                    Image(systemName: paused ? "record.circle" : "pause.fill")
                        .frame(width: 28, height: 28)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel(paused ? "Resume recording" : "Pause recording")

                Spacer(minLength: 0)

                Button {
                    recorder.stop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.recording)
                .accessibilityLabel("Stop recording")
            }
            .controlSize(.large)
        }
        .padding(14)
        .background(Palette.recording.opacity(0.08), in: .rect(cornerRadius: 16, style: .continuous))
    }

    private func start() async {
        startError = nil
        if case .failed = recorder.phase { recorder.reset() }
        starting = true
        defer { starting = false }
        history.clear()
        do {
            try await recorder.start()
        } catch {
            startError = error.localizedDescription
        }
    }

    /// "1:05 / 10:00".
    nonisolated public static func timeText(elapsed: TimeInterval, cap: TimeInterval) -> String {
        "\(UIFormat.clock(elapsed)) / \(UIFormat.clock(cap))"
    }
}

/// Bars for the recent input levels.
private struct LevelMeter: View {
    var samples: [Float]
    var active: Bool

    var body: some View {
        GeometryReader { geo in
            let count = max(samples.count, 1)
            let gap: CGFloat = 3
            let width = max(1, (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .center, spacing: gap) {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, s in
                    Capsule()
                        .fill(active ? AnyShapeStyle(Palette.recording.opacity(0.8)) : AnyShapeStyle(.tertiary))
                        .frame(width: width, height: max(3, geo.size.height * CGFloat(s)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Fake

/// A recorder that records nothing: for previews and UI tests. `start()` succeeds unless
/// `startError` is set; while recording it makes up a level and a clock.
@MainActor
@Observable
public final class PreviewRecorder: RecorderControlling {
    public private(set) var phase: RecorderPhase
    public private(set) var elapsed: TimeInterval
    public private(set) var level: Float = 0
    public let maxDuration: TimeInterval
    /// When set, `start()` throws this message.
    public var startError: String?
    /// Whether `start()` runs a clock (off for snapshots).
    @ObservationIgnored public var animates = true
    @ObservationIgnored private var clock: Task<Void, Never>?

    public init(phase: RecorderPhase = .idle, elapsed: TimeInterval = 0, level: Float = 0, maxDuration: TimeInterval = 600) {
        self.phase = phase
        self.elapsed = elapsed
        self.level = level
        self.maxDuration = maxDuration
    }

    public func start() async throws {
        if let startError { throw PreviewRecorderError(message: startError) }
        elapsed = 0
        phase = .recording
        runClock()
    }

    public func pause() {
        guard phase == .recording else { return }
        phase = .paused
        level = 0
    }

    public func resume() {
        guard phase == .paused else { return }
        phase = .recording
    }

    public func stop() {
        guard phase == .recording || phase == .paused else { return }
        finish(reachedLimit: false)
    }

    public func discard() {
        clock?.cancel()
        elapsed = 0
        level = 0
        phase = .idle
    }

    public func reset() {
        clock?.cancel()
        elapsed = 0
        level = 0
        phase = .idle
    }

    /// Advances the clock as if `seconds` passed while recording (tests).
    public func advance(by seconds: TimeInterval, level: Float) {
        guard phase == .recording else { return }
        elapsed += seconds
        self.level = level
        if elapsed >= maxDuration {
            elapsed = maxDuration
            finish(reachedLimit: true)
        }
    }

    private func finish(reachedLimit: Bool) {
        clock?.cancel()
        level = 0
        phase = .finished(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "preview-recording.m4a"),
            durationSeconds: elapsed, reachedLimit: reachedLimit)
    }

    private func runClock() {
        guard animates else { return }
        clock?.cancel()
        clock = Task { [weak self] in
            var t = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                t += 0.1
                self?.advance(by: self?.phase == .recording ? 0.1 : 0, level: Float(0.35 + 0.3 * sin(t * 5) * sin(t * 1.3)))
            }
        }
    }
}

public struct PreviewRecorderError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

#Preview("Idle") {
    RecorderView(recorder: PreviewRecorder()) { _, _ in }.padding()
}

#Preview("Recording") {
    RecorderView(recorder: PreviewRecorder(phase: .recording, elapsed: 65, level: 0.6)) { _, _ in }.padding()
}

#Preview("Paused, dark") {
    RecorderView(recorder: PreviewRecorder(phase: .paused, elapsed: 421)) { _, _ in }
        .padding()
        .preferredColorScheme(.dark)
}

#Preview("Mic denied") {
    RecorderView(recorder: PreviewRecorder(phase: .failed(message: "Microphone access is off. Turn it on in Settings > Between > Microphone."))) { _, _ in }
        .padding()
}

#Preview("Recording, accessibility size") {
    RecorderView(recorder: PreviewRecorder(phase: .recording, elapsed: 599, level: 0.9)) { _, _ in }
        .padding()
        .dynamicTypeSize(.accessibility3)
}
