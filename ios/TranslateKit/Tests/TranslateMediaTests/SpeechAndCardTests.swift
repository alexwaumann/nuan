import AVFoundation
import CoreGraphics
import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

@testable import TranslateMedia

@Suite("Speech encoding and audio card")
struct SpeechAndCardTests {
    @Test func encodesAWAVFileToAAC() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "tts.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 2, frequency: 300, sampleRate: 24_000)
        let m4a = dir.appending(path: "tts.m4a")

        let out = try await SpeechAudioEncoder.encode(wavFile: wav, to: m4a)

        #expect(abs(out.durationSeconds - 2) < 0.01)
        let info = try await tracks(of: m4a)
        #expect(info.count == 1)
        #expect(info.first?.codec == kAudioFormatMPEG4AAC)
        #expect(info.first?.channels == 1)
        #expect(info.first?.sampleRate == 24_000)
        #expect(abs(try await duration(of: m4a) - 2) < 0.1)
        // 64 kbps at most (a pure tone needs fewer bits; speech lands near 64 kbps).
        #expect(out.byteCount > 4_000 && out.byteCount < 20_000, "\(out.byteCount) bytes")
        #expect(try AVAudioPlayer(contentsOf: m4a).duration > 1.9)
    }

    @Test func encodesWAVDataAndRawPCM() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = try SyntheticMedia.wavData(seconds: 1)

        let fromData = try await SpeechAudioEncoder.encode(wavData: wav, to: dir.appending(path: "a.m4a"))
        #expect(abs(fromData.durationSeconds - 1) < 0.01)

        let pcm = wav.dropFirst(44)
        let fromPCM = try await SpeechAudioEncoder.encode(
            audio: Data(pcm), mimeType: "audio/L16;codec=pcm;rate=24000", to: dir.appending(path: "b.m4a"))
        #expect(abs(fromPCM.durationSeconds - 1) < 0.01)

        let sniffed = try await SpeechAudioEncoder.encode(
            audio: wav, mimeType: "application/octet-stream", to: dir.appending(path: "c.m4a"))
        #expect(abs(sniffed.durationSeconds - 1) < 0.01)

        // Odd offsets in Data slices must not matter.
        let slice = (Data([0]) + wav).dropFirst()
        _ = try await SpeechAudioEncoder.encode(wavData: slice, to: dir.appending(path: "d.m4a"))

        let fixture = try await SpeechAudioEncoder.encode(
            wavFile: Fixtures.media("thai-sample.wav"), to: dir.appending(path: "thai.m4a"))
        #expect(abs(fixture.durationSeconds - (try await duration(of: Fixtures.media("thai-sample.wav")))) < 0.05)

        await #expect(throws: MediaError.self) {
            try await SpeechAudioEncoder.encode(wavData: Data("not a wav".utf8), to: dir.appending(path: "e.m4a"))
        }
    }

    @Test func buildsAnIPhoneFriendlyAudioCard() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "tts.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 2, frequency: 300)
        let m4a = dir.appending(path: "tts.m4a")
        _ = try await SpeechAudioEncoder.encode(wavFile: wav, to: m4a)
        let card = dir.appending(path: "card.mp4")

        let out = try await AudioCardRenderer.render(audio: m4a, to: card)

        let info = try await tracks(of: card)
        let video = try #require(info.first { $0.mediaType == .video })
        let audio = try #require(info.first { $0.mediaType == .audio })
        #expect(video.codec == kCMVideoCodecType_H264)
        #expect(video.width == 720 && video.height == 720)
        #expect(audio.codec == kAudioFormatMPEG4AAC)
        #expect(audio.channels == 1)
        #expect(h264Profile(video.formatDescription) == 77, "H.264 Main")
        #expect(fileSize(card) < 200_000)
        #expect(out.byteCount == fileSize(card))
        // No stray temporary files next to the output.
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["tts.wav", "tts.m4a", "card.mp4"])

        // Duration: the audio rounded up to a whole frame at 30 fps, and never under 3 seconds.
        let audioSeconds = try await duration(of: m4a)
        let cardSeconds = try await duration(of: card)
        #expect(abs(out.durationSeconds - AudioCardRenderer.cardDuration(forAudioDuration: audioSeconds)) < 0.001)
        #expect(cardSeconds >= audioSeconds - 0.01 && cardSeconds <= max(audioSeconds, 3) + 0.05, "\(cardSeconds) vs \(audioSeconds)")
        #expect(abs(video.timeRange.duration.seconds - out.durationSeconds) < 0.01)
    }

    @Test func cardPassesAudioThroughAndUsesTheSpecifiedGOP() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "long.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 12.2, frequency: 300)
        let m4a = dir.appending(path: "long.m4a")
        _ = try await SpeechAudioEncoder.encode(wavFile: wav, to: m4a)
        let card = dir.appending(path: "card.mp4")
        let out = try await AudioCardRenderer.render(audio: m4a, to: card)
        #expect(abs(out.durationSeconds - 12.2) < 0.001)

        // Video: 366 frames at 30 fps, a keyframe at least every 30 frames.
        let asset = AVURLAsset(url: card)
        let videoTrack = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var times: [Double] = []
        var keyframes: [Int] = []
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            if !notSync { keyframes.append(times.count) }
            times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        #expect(times.count == 366)
        #expect(times.first == 0)
        #expect(abs((times.last ?? 0) - 365.0 / 30) < 0.001)
        #expect(keyframes.first == 0)
        #expect(zip(keyframes, keyframes.dropFirst()).allSatisfy { $1 - $0 <= 30 }, "\(keyframes)")

        // Audio: the same AAC packets as the source (no re-encode).
        let source = try await audioPackets(of: m4a)
        let passed = try await audioPackets(of: card)
        #expect(source.reduce(Data(), +) == passed.reduce(Data(), +), "\(source.count) vs \(passed.count) buffers, \(source.map(\.count).reduce(0, +)) vs \(passed.map(\.count).reduce(0, +)) bytes")
    }

    @Test func cardFrameHasTheSpecifiedColorsAndGeometry() async throws {
        let image = try #require(AudioCardRenderer.frameImage(levels: Array(repeating: Float(2608) / 32_768, count: 600)))
        #expect(image.width == 720 && image.height == 720)
        let pixels = try rgba(image)
        func at(_ x: Int, _ y: Int) -> [UInt8] { Array(pixels[(y * 720 + x) * 4..<(y * 720 + x) * 4 + 3]) }
        #expect(at(5, 5) == [0x1E, 0x1B, 0x2E])
        #expect(at(39, 300) == [0x1E, 0x1B, 0x2E])
        #expect(at(40, 210) == [0x2A, 0x25, 0x40])
        #expect(at(679, 509) == [0x2A, 0x25, 0x40])
        #expect(at(680, 300) == [0x1E, 0x1B, 0x2E])
        #expect(at(360, 510) == [0x1E, 0x1B, 0x2E])
        // Waveform: 62 px bar for the mean level of a 1/8 sine, rows 250 + 79 ... 250 + 140, columns 60 ... 659.
        #expect(at(60, 360) == [0xF4, 0xA2, 0x61])
        #expect(at(659, 329) == [0xF4, 0xA2, 0x61])
        #expect(at(659, 390) == [0xF4, 0xA2, 0x61])
        #expect(at(300, 328) == [0x2A, 0x25, 0x40])
        #expect(at(300, 391) == [0x2A, 0x25, 0x40])
        #expect(at(59, 360) == [0x2A, 0x25, 0x40])
        #expect(at(660, 360) == [0x2A, 0x25, 0x40])
    }

    @Test func decodedCardShowsTheFrame() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "tts.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 1.2, frequency: 300, amplitudes: [0.9])
        let m4a = dir.appending(path: "tts.m4a")
        _ = try await SpeechAudioEncoder.encode(wavFile: wav, to: m4a)
        let card = dir.appending(path: "card.mp4")
        _ = try await AudioCardRenderer.render(audio: m4a, to: card)

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: card))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (frame, _) = try await generator.image(at: .zero)
        let pixels = try rgba(frame)
        func near(_ x: Int, _ y: Int, _ rgb: [Int]) -> Bool {
            let p = Array(pixels[(y * frame.width + x) * 4..<(y * frame.width + x) * 4 + 3]).map(Int.init)
            // BGRA -> BT.709 4:2:0 -> sRGB moves saturated colors by up to ~12 levels.
            let ok = zip(p, rgb).allSatisfy { abs($0 - $1) <= 16 }
            if !ok { print("[TranslateMedia] pixel \(x),\(y) = \(p), expected \(rgb)") }
            return ok
        }
        #expect(frame.width == 720)
        #expect(near(10, 10, [0x1E, 0x1B, 0x2E]))
        #expect(near(50, 220, [0x2A, 0x25, 0x40]))
        #expect(near(360, 360, [0xF4, 0xA2, 0x61]))
    }

    @Test func waveformMatchesShowwavespic() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // ffmpeg: `sine=f=300:r=24000:d=2` (amplitude 1/8) through showwavespic=s=600x220:scale=sqrt:draw=full
        // gives a 62 px bar, rows 79...140, in every column.
        let wav = dir.appending(path: "sine.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 2, frequency: 300, sampleRate: 24_000, amplitudes: [0.125])
        let levels = try await WaveformRenderer.levels(of: wav)
        #expect(levels.count == 600)
        let heights = Set(levels.map { WaveformRenderer.barHeight(level: $0, height: 220) })
        #expect(heights.isSubset(of: [61, 62]), "\(heights)")

        let image = try #require(WaveformRenderer.image(levels: levels))
        #expect(image.width == 600 && image.height == 220)
        let pixels = try rgba(image)
        let column = (0..<220).filter { pixels[($0 * 600 + 300) * 4 + 3] > 0 }
        #expect(column.first == 79 && column.last == 140)

        let still = try await WaveformRenderer.waveformImage(for: Fixtures.media("reply.m4a"))
        #expect(still.width == 600)
    }

    @Test func cardCancellationRemovesTheFile() async throws {
        let dir = try SyntheticMedia.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "long.wav")
        try SyntheticMedia.writeWAV(wav, seconds: 300, frequency: 300)
        let m4a = dir.appending(path: "long.m4a")
        _ = try await SpeechAudioEncoder.encode(wavFile: wav, to: m4a)
        let card = dir.appending(path: "card.mp4")
        let task = Task { try await AudioCardRenderer.render(audio: m4a, to: card) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: card.path))
    }

    @Test func cardDurationRounding() {
        #expect(AudioCardRenderer.cardDuration(forAudioDuration: 0.1) == 3.0)
        #expect(AudioCardRenderer.cardDuration(forAudioDuration: 2.4) == 3.0)
        #expect(AudioCardRenderer.cardDuration(forAudioDuration: 3.0) == 3.0)
        #expect(abs(AudioCardRenderer.cardDuration(forAudioDuration: 3.01) - 91.0 / 30) < 1e-9)
        #expect(abs(AudioCardRenderer.cardDuration(forAudioDuration: 12.2) - 12.2) < 1e-9)
    }
}

/// `profile_idc` from the avcC atom.
func h264Profile(_ format: CMFormatDescription?) -> Int? {
    guard let format,
        let atoms = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
        let avcC = atoms["avcC"] as? Data, avcC.count > 1
    else { return nil }
    return Int(avcC[avcC.startIndex + 1])
}

/// Every compressed audio packet, for a byte-for-byte passthrough check.
func audioPackets(of url: URL) async throws -> [Data] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    reader.startReading()
    var packets: [Data] = []
    while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        packets.append(data)
    }
    return packets
}

/// RGBA8 (sRGB, unpremultiplied enough for opaque pixels) copy of an image.
func rgba(_ image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    try #require(ok)
    return pixels
}
