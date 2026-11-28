import AVFoundation
import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

@testable import TranslateMedia

/// Probing and audio extraction of audio files and screen recordings, plus peak accuracy.
@Suite("Probe and extract")
struct ProbeAndExtractTests {
    @Test func probesAScreenRecordingAsVideoWithAudio() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rec = dir.appending(path: "rec.mp4")
        try await SyntheticMedia.writeMovie(rec)

        let probe = try await MediaProbe.probe(rec)
        #expect(probe.hasAudio)
        #expect(probe.hasVideo)
        #expect(probe.route == .extract)
        #expect(abs((probe.durationSeconds ?? 0) - 2) < 0.1)
        try probe.requireAudio()
        let info = try await tracks(of: rec)
        #expect(info.contains { $0.mediaType == .audio && $0.codec == kAudioFormatMPEG4AAC })
        #expect(info.contains { $0.mediaType == .video && $0.codec == kCMVideoCodecType_H264 })
    }

    @Test func detectsVideoWithoutAudio() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "noaudio.mp4")
        try await SyntheticMedia.writeMovie(file, audio: .none)

        let probe = try await MediaProbe.probe(file)
        #expect(!probe.hasAudio)
        #expect(probe.hasVideo)
        #expect(throws: MediaError("This video has no audio track, so there is nothing to translate.")) {
            try probe.requireAudio()
        }
        #expect(throws: MediaError("This file has no audio track.")) {
            try MediaProbeResult(hasAudio: false, hasVideo: false, durationSeconds: nil).requireAudio()
        }
    }

    @Test func rejectsNonMedia() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "x.txt")
        try Data("hello".utf8).write(to: file)
        await #expect(throws: MediaError("Could not read this file as audio or video (unsupported or corrupt format).")) {
            try await MediaProbe.probe(file)
        }
        // Same with a media extension.
        let fake = dir.appending(path: "fake.m4a")
        try Data(repeating: 7, count: 4096).write(to: fake)
        await #expect(throws: MediaError(MediaMessages.unreadable)) { try await MediaProbe.probe(fake) }
    }

    @Test(arguments: ["thai-sample.wav", "source.m4a", "reply.m4a"])
    func probesAudioFixtures(name: String) async throws {
        let probe = try await MediaProbe.probe(Fixtures.media(name))
        #expect(probe.hasAudio)
        #expect(!probe.hasVideo)
        #expect((probe.durationSeconds ?? 0) > 0.5)
    }

    @Test func probesTheCardFixtureAsVideo() async throws {
        let probe = try await MediaProbe.probe(Fixtures.media("card.mp4"))
        #expect(probe.hasAudio && probe.hasVideo)
    }

    @Test func extractsCompactMonoAACWithoutVideo() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rec = dir.appending(path: "rec.mp4")
        try await SyntheticMedia.writeMovie(rec)
        let out = dir.appending(path: "out.m4a")

        let result = try await AudioExtractor.extract(from: rec, to: out)

        let info = try await tracks(of: out)
        #expect(info.count == 1)
        let audio = try #require(info.first)
        #expect(audio.mediaType == .audio)
        #expect(audio.codec == kAudioFormatMPEG4AAC)
        #expect(audio.channels == 1)
        #expect(audio.sampleRate == 24_000)
        #expect(result.peakDBFS > -30)
        #expect(!result.isSilent)
        try result.checkNotSilent()
        #expect(abs(result.durationSeconds - 2) < 0.05)
        #expect(abs(try await duration(of: out) - 2) < 0.1)
        #expect(result.byteCount == fileSize(out))
        // 48 kbps for 2 s is about 12 KB.
        #expect(result.byteCount > 4_000 && result.byteCount < 30_000)
        // It plays.
        let player = try AVAudioPlayer(contentsOf: out)
        #expect(player.duration > 1.9)
        #expect(try await AVURLAsset(url: out).load(.isPlayable))
        // The input is left for the caller to delete.
        #expect(FileManager.default.fileExists(atPath: rec.path))
    }

    @Test func flagsSilence() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "silent.mp4")
        try await SyntheticMedia.writeMovie(file, audio: .silent)
        let out = dir.appending(path: "silent.m4a")

        let result = try await AudioExtractor.extract(from: file, to: out)

        #expect(result.peakDBFS < -70)
        #expect(result.isSilent)
        #expect(
            throws: MediaError(
                "The audio track is silent. If this is a screen recording, make sure the app's sound was playing and not muted."
            )
        ) { try result.checkNotSilent() }
        #expect(throws: MediaError(MediaMessages.silent)) { try MediaLimits.checkNotSilent(peakDBFS: -70.5) }
        try MediaLimits.checkNotSilent(peakDBFS: -69.5)
    }

    @Test(arguments: [
        // (amplitudes per channel, expected peak dBFS of the mono mix)
        ([0.5], -6.0206),
        ([0.25], -12.0412),
        ([0.5, 0.5], -6.0206),
        // ffmpeg's `-ac 1` averages channels; so do we.
        ([0.5, 0.0], -12.0412),
        ([0.01], -40.0),
    ])
    func measuresPeakAccurately(amplitudes: [Double], expected: Double) async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "tone.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 1, frequency: 440, sampleRate: 48_000, amplitudes: amplitudes, sample: .float32)
        let result = try await AudioExtractor.extract(from: wav, to: dir.appending(path: "tone.m4a"))
        #expect(abs(result.peakDBFS - expected) < 0.15, "peak \(result.peakDBFS) dBFS, expected \(expected)")
        #expect(abs(result.durationSeconds - 1) < 0.01)
    }

    @Test func digitalSilenceIsMinusInfinity() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "zero.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 0.5, amplitudes: [0])
        let result = try await AudioExtractor.extract(from: wav, to: dir.appending(path: "zero.m4a"))
        #expect(result.peakDBFS == -.infinity)
    }

    @Test(arguments: ["thai-sample.wav", "source.m4a", "card.mp4"])
    func extractsFixtures(name: String) async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = Fixtures.media(name)
        let out = dir.appending(path: "out.m4a")
        let result = try await AudioExtractor.extract(from: input, to: out)
        let original = try await duration(of: input)
        #expect(abs(result.durationSeconds - original) < 0.1, "\(result.durationSeconds) vs \(original)")
        #expect(result.peakDBFS > -40 && result.peakDBFS <= 0.5)
        let info = try await tracks(of: out)
        #expect(info.map(\.channels) == [1])
        #expect(info.map(\.sampleRate) == [24_000])
    }

    @Test func extractFailsWithThePipelineWording() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "noaudio.mp4")
        try await SyntheticMedia.writeMovie(file, audio: .none)
        let out = dir.appending(path: "out.m4a")
        do {
            _ = try await AudioExtractor.extract(from: file, to: out)
            Issue.record("expected a failure")
        } catch let error as MediaError {
            #expect(error.message.hasPrefix("Could not extract audio: "))
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func cancellationStopsAndRemovesTheOutput() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "long.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 600, sampleRate: 48_000)
        let out = dir.appending(path: "long.m4a")

        let started = ContinuousClock.now
        let task = Task { try await AudioExtractor.extract(from: wav, to: out) }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(!FileManager.default.fileExists(atPath: out.path))

        // Cancelled before starting.
        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AudioExtractor.extract(from: wav, to: out)
        }
        await #expect(throws: CancellationError.self) { try await early.value }
    }
}
