import AVFoundation
import CoreVideo
import Foundation
import Testing

/// Generates test media in code (no binary fixtures beyond the shared samples).
enum SyntheticMedia {
    /// A fresh temporary directory for one test.
    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "TranslateMediaTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    enum Sample: Sendable {
        case int16
        case float32
    }

    /// Writes a WAV of a sine tone, streaming in chunks. `amplitudes` gives one amplitude per channel.
    static func writeWAV(
        _ url: URL, seconds: Double, frequency: Double = 440, sampleRate: Int = 24_000, amplitudes: [Double] = [0.5],
        sample: Sample = .int16
    ) throws {
        let channels = amplitudes.count
        let frames = Int(seconds * Double(sampleRate))
        let bytesPerSample = sample == .int16 ? 2 : 4
        let dataBytes = frames * channels * bytesPerSample
        var header = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { header.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: "RIFF".utf8)
        u32(36 + dataBytes)
        header.append(contentsOf: "WAVEfmt ".utf8)
        u32(16)
        u16(sample == .int16 ? 1 : 3)
        u16(channels)
        u32(sampleRate)
        u32(sampleRate * channels * bytesPerSample)
        u16(channels * bytesPerSample)
        u16(bytesPerSample * 8)
        header.append(contentsOf: "data".utf8)
        u32(dataBytes)

        FileManager.default.createFile(atPath: url.path, contents: header)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let chunkFrames = 48_000
        var frame = 0
        while frame < frames {
            let n = min(chunkFrames, frames - frame)
            var floats = [Float](repeating: 0, count: n * channels)
            for i in 0..<n {
                let s = sin(2 * Double.pi * frequency * Double(frame + i) / Double(sampleRate))
                for (c, a) in amplitudes.enumerated() { floats[i * channels + c] = Float(s * a) }
            }
            let chunk: Data
            switch sample {
            case .int16:
                let ints = floats.map { Int16(clamping: Int(($0 * 32_767).rounded())).littleEndian }
                chunk = ints.withUnsafeBytes { Data($0) }
            case .float32:
                chunk = floats.withUnsafeBytes { Data($0) }
            }
            try handle.write(contentsOf: chunk)
            frame += n
        }
    }

    /// WAV bytes in memory (for `SpeechAudioEncoder.encode(wavData:)`).
    static func wavData(seconds: Double, frequency: Double = 300, sampleRate: Int = 24_000, amplitude: Double = 0.5)
        throws -> Data
    {
        let url = try tempDir().appending(path: "tone.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try writeWAV(url, seconds: seconds, frequency: frequency, sampleRate: sampleRate, amplitudes: [amplitude])
        return try Data(contentsOf: url)
    }

    enum MovieAudio: Sendable {
        case none
        case tone
        case silent
    }

    /// A short "screen recording": H.264 320x240 at 10 fps plus stereo 44.1 kHz AAC (440 Hz tone or
    /// digital silence), like `makeScreenRecording` in server/test/helpers.ts.
    static func writeMovie(_ url: URL, seconds: Double = 2, audio: MovieAudio = .tone) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240,
            ])
        writer.add(video)

        let sampleRate = 44_100.0
        var stereo = AudioChannelLayout()
        stereo.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let pcmFormat = try pcmFormatDescription(sampleRate: sampleRate, channels: 2)
        var audioInput: AVAssetWriterInput?
        if audio != .none {
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: sampleRate,
                    AVEncoderBitRateKey: 128_000,
                    AVChannelLayoutKey: Data(bytes: &stereo, count: MemoryLayout<AudioChannelLayout>.size),
                ],
                sourceFormatHint: pcmFormat)
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }
        #expect(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        let fps = 10
        let frames = Int(seconds * Double(fps))
        let audioFrames = Int(seconds * sampleRate)
        var audioWritten = 0
        for i in 0..<frames {
            while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.featureUnsupported) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.featureUnsupported) }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(i * 12 % 255), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps))))

            if let audioInput {
                let until = min(audioFrames, Int(Double(i + 1) / Double(fps) * sampleRate))
                while audioWritten < until {
                    let n = min(4_096, until - audioWritten)
                    var samples = [Float](repeating: 0, count: n * 2)
                    if audio == .tone {
                        for f in 0..<n {
                            let v = Float(0.5 * sin(2 * Double.pi * 440 * Double(audioWritten + f) / sampleRate))
                            samples[2 * f] = v
                            samples[2 * f + 1] = v
                        }
                    }
                    let sb = try sampleBuffer(samples, frames: n, format: pcmFormat, offset: audioWritten, rate: sampleRate)
                    while !audioInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                    #expect(audioInput.append(sb))
                    audioWritten += n
                }
            }
        }
        video.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
    }

    static func pcmFormatDescription(sampleRate: Double, channels: Int) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else { throw CocoaError(.featureUnsupported) }
        return format
    }

    static func sampleBuffer(_ samples: [Float], frames: Int, format: CMAudioFormatDescription, offset: Int, rate: Double)
        throws -> CMSampleBuffer
    {
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw CocoaError(.featureUnsupported) }
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: Int64(offset), timescale: CMTimeScale(rate)), packetDescriptions: nil,
            sampleBufferOut: &sb)
        guard let sb else { throw CocoaError(.featureUnsupported) }
        return sb
    }
}

/// Facts about a media file as AVFoundation sees it (the tests' ffprobe).
struct TrackInfo: Sendable {
    var mediaType: AVMediaType
    var codec: FourCharCode
    var channels: Int
    var sampleRate: Double
    var width: Int
    var height: Int
    var timeRange: CMTimeRange
    var formatDescription: CMFormatDescription?
}

func tracks(of url: URL) async throws -> [TrackInfo] {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    var result: [TrackInfo] = []
    for track in try await asset.load(.tracks) {
        let (formats, range) = try await track.load(.formatDescriptions, .timeRange)
        let format = formats.first
        let asbd = format?.audioStreamBasicDescription
        let dims = format.map { CMVideoFormatDescriptionGetDimensions($0) }
        result.append(
            TrackInfo(
                mediaType: track.mediaType, codec: format?.mediaSubType.rawValue ?? 0,
                channels: Int(asbd?.mChannelsPerFrame ?? 0), sampleRate: asbd?.mSampleRate ?? 0,
                width: Int(dims?.width ?? 0), height: Int(dims?.height ?? 0), timeRange: range,
                formatDescription: format))
    }
    return result
}

func duration(of url: URL) async throws -> Double {
    try await AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]).load(.duration).seconds
}

func fileSize(_ url: URL) -> Int {
    (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
}

func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
