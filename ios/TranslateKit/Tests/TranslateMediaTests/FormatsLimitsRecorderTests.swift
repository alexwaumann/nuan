import AVFoundation
import Darwin
import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

@testable import TranslateMedia

@Test(arguments: ["thai-sample.wav", "card.mp4", "reply.m4a", "source.m4a"])
func mediaFixtureIsBundled(fileName: String) throws {
    let size = try FileManager.default.attributesOfItem(atPath: Fixtures.media(fileName).path)[.size] as? Int
    #expect((size ?? 0) > 1000)
}

@Suite("Request size guard")
struct RequestSizeTests {
    @Test func estimateIsBase64PlusOverhead() {
        #expect(MediaLimits.estimatedRequestBytes(audioByteCount: 0, overheadBytes: 0) == 0)
        #expect(MediaLimits.estimatedRequestBytes(audioByteCount: 1, overheadBytes: 0) == 4)
        #expect(MediaLimits.estimatedRequestBytes(audioByteCount: 3, overheadBytes: 0) == 4)
        #expect(MediaLimits.estimatedRequestBytes(audioByteCount: 4, overheadBytes: 0) == 8)
        #expect(MediaLimits.estimatedRequestBytes(audioByteCount: 3_000_000, overheadBytes: 100) == 4_000_100)
        #expect(MediaLimits.maxRequestBytes == Int(19.5 * 1024 * 1024))
    }

    @Test func guardUsesTheTooLargeWording() throws {
        // 16 MB of audio is 21.3 MB of base64: over the limit.
        #expect(throws: MediaError("Request too large for the model (over 20 MB). Try a shorter recording.")) {
            try MediaLimits.checkRequestSize(audioByteCount: 16_000_000)
        }
        // A 10-minute recording at 48 kbps is about 3.6 MB: fine.
        try MediaLimits.checkRequestSize(audioByteCount: 3_600_000)
        // The boundary.
        let overhead = MediaLimits.defaultRequestOverheadBytes
        let maxAudio = (MediaLimits.maxRequestBytes - overhead) / 4 * 3
        try MediaLimits.checkRequestSize(audioByteCount: maxAudio)
        #expect(throws: MediaError.self) { try MediaLimits.checkRequestSize(audioByteCount: maxAudio + 3) }
    }

    @Test func guardReadsTheFileSize() throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.m4a")
        try Data(count: 3_000).write(to: file)
        #expect(try MediaLimits.estimatedRequestBytes(audioFile: file, overheadBytes: 0) == 4_000)
        try MediaLimits.checkRequestSize(audioFile: file)
    }
}

@Suite("Ogg and WebM")
struct OggWebMTests {
    @Test func opusVoiceNoteIsReadOrPassedThrough() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let ogg = try OggWriter.opusVoiceNote(seconds: 3) else {
            Issue.record("No Opus encoder on this OS; cannot build an Ogg/Opus sample")
            return
        }
        let file = dir.appending(path: "voice.ogg")
        try ogg.write(to: file)
        #expect(ContainerSniffer.sniff(file) == .oggOpus)
        let parsed = try #require(ContainerSniffer.oggDuration(file))
        #expect(abs(parsed - 3) < 0.05, "\(parsed)")

        let probe = try await MediaProbe.probe(file)
        #expect(probe.hasAudio && !probe.hasVideo)
        let readsOgg = probe.route == .extract
        print("[TranslateMedia] AVFoundation reads Ogg/Opus on this OS: \(readsOgg)")
        let prepared = try await MediaIngest.prepare(input: file, output: dir.appending(path: "voice.m4a"))
        if readsOgg {
            guard case .extracted(let extraction) = prepared else {
                Issue.record("expected extraction")
                return
            }
            #expect(abs(extraction.durationSeconds - 3) < 0.1)
            #expect(abs(extraction.peakDBFS - -6) < 1.5, "\(extraction.peakDBFS)")
            #expect(prepared.audioInput.mimeType == "audio/mp4")
        } else {
            #expect(prepared == .passthrough(AudioInput(fileURL: file, mimeType: "audio/ogg"), durationSeconds: parsed))
        }
    }

    @Test func oggThatAVFoundationCannotReadIsPassedThroughAsAudioOgg() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "odd.ogg")
        try OggWriter.unknownCodec().write(to: file)
        #expect(ContainerSniffer.sniff(file) == .ogg)
        let probe = try await MediaProbe.probe(file)
        #expect(probe.route == .passthrough(mimeType: "audio/ogg"))
        #expect(probe.hasAudio && !probe.hasVideo)
        let prepared = try await MediaIngest.prepare(input: file, output: dir.appending(path: "x.m4a"))
        #expect(prepared.audioInput == AudioInput(fileURL: file, mimeType: "audio/ogg"))
        #expect(MediaMessages.playbackUnavailable == "Playback isn't available for this format.")
    }

    @Test func webmGetsTheUnsupportedMessage() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // EBML header with DocType "webm", then a Segment with junk.
        var bytes: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0xF7, 0x81, 0x01]
        bytes += [0x42, 0xF2, 0x81, 0x04, 0x42, 0xF3, 0x81, 0x08, 0x42, 0x82, 0x84] + Array("webm".utf8)
        bytes += [0x42, 0x87, 0x81, 0x04, 0x42, 0x85, 0x81, 0x02]
        bytes += [0x18, 0x53, 0x80, 0x67, 0x01, 0, 0, 0, 0, 0, 0x10, 0] + Array(repeating: 0x11, count: 4096)
        let file = dir.appending(path: "voice.webm")
        try Data(bytes).write(to: file)
        #expect(ContainerSniffer.sniff(file) == .matroska)
        await #expect(throws: MediaError("This audio format isn't supported. Share it as m4a, mp3 or a video.")) {
            try await MediaProbe.probe(file)
        }
    }
}

@Suite("Recorder")
@MainActor
struct RecorderTests {
    @Test func settingsAreCompactMonoAAC() {
        let s = AudioRecorder.settings
        #expect(s[AVFormatIDKey] as? AudioFormatID == kAudioFormatMPEG4AAC)
        #expect(s[AVSampleRateKey] as? Double == 24_000)
        #expect(s[AVNumberOfChannelsKey] as? Int == 1)
        #expect(s[AVEncoderBitRateKey] as? Int == 48_000)
        #expect(AudioRecorder().maxDuration == 600)
    }

    @Test func levelMapping() {
        #expect(AudioRecorder.normalizedLevel(0) == 1)
        #expect(AudioRecorder.normalizedLevel(-30) == 0.5)
        #expect(AudioRecorder.normalizedLevel(-60) == 0)
        #expect(AudioRecorder.normalizedLevel(-160) == 0)
        #expect(AudioRecorder.normalizedLevel(-.infinity) == 0)
    }

    @Test func controlsAreNoOpsWhenIdle() {
        let recorder = AudioRecorder()
        recorder.pause()
        recorder.resume()
        recorder.stop()
        #expect(recorder.state == .idle)
        recorder.discard()
        #expect(recorder.state == .idle)
        #expect(recorder.elapsed == 0)
    }
}

/// Memory stays flat while extracting a long file (the share extension has about 120 MB).
@Suite("Memory", .serialized)
struct MemoryTests {
    @Test func extractionOfALongFileKeepsMemoryFlat() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 5 minutes of 48 kHz float stereo: 115 MB on disk and in memory if it were not streamed.
        let wav = dir.appending(path: "long.wav")
        try SyntheticMedia.writeWAV(
            wav, seconds: 300, frequency: 440, sampleRate: 48_000, amplitudes: [0.3, 0.3], sample: .float32)

        let sampler = FootprintSampler()
        let baseline = footprint()
        sampler.start()
        let result = try await AudioExtractor.extract(from: wav, to: dir.appending(path: "long.m4a"))
        let peak = sampler.stop()
        let growthMB = Double(max(0, peak - baseline)) / 1_048_576
        print("[TranslateMedia] extraction of 5 min stereo: footprint growth \(String(format: "%.1f", growthMB)) MB")
        #expect(abs(result.durationSeconds - 300) < 0.1)
        // Other suites run in parallel and add noise; a non-streaming implementation would add 100s of MB.
        #expect(growthMB < 40)
    }
}

func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

/// Samples the process footprint on a background thread and keeps the maximum.
final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var maximum = 0

    func start() {
        lock.withLock {
            running = true
            maximum = footprint()
        }
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let now = footprint()
                lock.withLock { maximum = max(maximum, now) }
                usleep(5_000)
            }
        }
    }

    func stop() -> Int {
        lock.withLock {
            running = false
            return maximum
        }
    }
}
