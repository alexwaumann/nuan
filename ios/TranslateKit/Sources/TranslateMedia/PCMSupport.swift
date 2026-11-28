import Accelerate
import AVFoundation
import CoreMedia
import Foundation
import TranslateCore

/// A pull source of mono Float32 samples. The returned buffer stays valid until the next call.
protocol MonoChunkSource: AnyObject {
    var sampleRate: Double { get }
    /// The next chunk, or nil at the end.
    func nextChunk() throws -> UnsafeBufferPointer<Float>?
    func cancel()
}

/// A growable scratch buffer of floats that is reused across chunks (keeps memory flat).
final class FloatScratch {
    private(set) var pointer: UnsafeMutablePointer<Float>
    private(set) var capacity: Int

    init(capacity: Int = 16_384) {
        self.capacity = capacity
        pointer = .allocate(capacity: capacity)
    }

    deinit { pointer.deallocate() }

    func reserve(_ count: Int) {
        guard count > capacity else { return }
        pointer.deallocate()
        capacity = max(count, capacity * 2)
        pointer = .allocate(capacity: capacity)
    }
}

enum PCM {
    /// Average `channels` interleaved channels of `frames` frames from `source` into `destination` (mono).
    /// Matches ffmpeg's `-ac 1` downmix (equal weights).
    static func downmix(
        _ source: UnsafePointer<Float>, channels: Int, frames: Int, into destination: UnsafeMutablePointer<Float>
    ) {
        guard frames > 0 else { return }
        if channels == 1 {
            if source != UnsafePointer(destination) { destination.update(from: source, count: frames) }
            return
        }
        let n = vDSP_Length(frames)
        let stride = vDSP_Stride(channels)
        // First channel copied, the rest added, then scaled.
        cblas_scopy(Int32(frames), source, Int32(channels), destination, 1)
        for c in 1..<channels {
            vDSP_vadd(source + c, stride, destination, 1, destination, 1, n)
        }
        var scale = 1 / Float(channels)
        vDSP_vsmul(destination, 1, &scale, destination, 1, n)
    }

    /// Largest absolute sample value.
    static func peak(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_maxmgv(base, 1, &result, vDSP_Length(samples.count))
        return result
    }

    /// Linear peak (full scale 1.0) to dBFS; digital silence is `-infinity`.
    static func dbfs(_ peak: Float) -> Double {
        peak > 0 ? 20 * log10(Double(peak)) : -.infinity
    }

    static func monoFloatFormat(sampleRate: Double) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        guard status == noErr, let format else { throw MediaError("Could not prepare audio format (\(status)).") }
        return format
    }

    /// A sample buffer that owns a copy of `samples`.
    static func sampleBuffer(
        _ samples: UnsafeBufferPointer<Float>, format: CMAudioFormatDescription, frameOffset: Int64, sampleRate: Double
    ) throws -> CMSampleBuffer {
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard status == noErr, let block, let base = samples.baseAddress else {
            throw MediaError("Could not allocate audio buffer (\(status)).")
        }
        status = CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        guard status == noErr else { throw MediaError("Could not fill audio buffer (\(status)).") }
        var buffer: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: samples.count,
            presentationTimeStamp: CMTime(value: frameOffset, timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer
        )
        guard status == noErr, let buffer else { throw MediaError("Could not create audio sample (\(status)).") }
        return buffer
    }

    /// AAC-LC mono settings for `AVAssetWriterInput`.
    static func aacSettings(sampleRate: Double, bitRate: Int) -> [String: any Sendable] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
            AVEncoderBitRateKey: bitRate,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
        ]
    }
}

/// Thread-safe cancellation flag with hooks.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var hooks: [@Sendable () -> Void] = []

    var isCancelled: Bool { lock.withLock { cancelled } }

    func onCancel(_ hook: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock {
            if cancelled { return true }
            hooks.append(hook)
            return false
        }
        if runNow { hook() }
    }

    func cancel() {
        let toRun = lock.withLock {
            if cancelled { return [@Sendable () -> Void]() }
            cancelled = true
            defer { hooks.removeAll() }
            return hooks
        }
        toRun.forEach { $0() }
    }
}

/// Streams a mono source into an AAC .m4a with `AVAssetWriter`, on a private queue,
/// with backpressure from `requestMediaDataWhenReady`. Memory stays at one chunk.
final class AACEncodeJob: @unchecked Sendable {
    struct Result {
        var frames: Int64
        var peak: Float
    }

    private let source: MonoChunkSource
    private let outputURL: URL
    private let bitRate: Int
    private let flag: CancelFlag
    private let errorPrefix: (String) -> String
    private let queue = DispatchQueue(label: "TranslateMedia.aac-encode")

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var format: CMAudioFormatDescription?
    private var frames: Int64 = 0
    private var peak: Float = 0
    private var done = false
    private var continuation: CheckedContinuation<Result, any Error>?

    init(
        source: MonoChunkSource, outputURL: URL, bitRate: Int, flag: CancelFlag = CancelFlag(),
        errorPrefix: @escaping (String) -> String = { $0 }
    ) {
        self.source = source
        self.outputURL = outputURL
        self.bitRate = bitRate
        self.flag = flag
        self.errorPrefix = errorPrefix
    }

    func run() async throws -> Result {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    private func start(_ continuation: CheckedContinuation<Result, any Error>) {
        self.continuation = continuation
        do {
            try? FileManager.default.removeItem(at: outputURL)
            let format = try PCM.monoFloatFormat(sampleRate: source.sampleRate)
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .m4a)
            writer.shouldOptimizeForNetworkUse = true
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: PCM.aacSettings(sampleRate: source.sampleRate, bitRate: bitRate),
                sourceFormatHint: format
            )
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MediaError(errorPrefix("The audio encoder rejected the settings.")) }
            writer.add(input)
            guard writer.startWriting() else {
                throw MediaError(errorPrefix(writer.error?.localizedDescription ?? "The audio writer did not start."))
            }
            writer.startSession(atSourceTime: .zero)
            self.writer = writer
            self.input = input
            self.format = format
            flag.onCancel { [weak self] in
                guard let self else { return }
                queue.async { self.source.cancel() }
            }
            input.requestMediaDataWhenReady(on: queue) { [self] in pump() }
        } catch {
            fail(error)
        }
    }

    private func pump() {
        guard !done, let input, let writer, let format else { return }
        while input.isReadyForMoreMediaData {
            if flag.isCancelled { return fail(CancellationError()) }
            do {
                let more: Bool = try autoreleasepool {
                    guard let chunk = try source.nextChunk() else { return false }
                    if chunk.isEmpty { return true }
                    peak = max(peak, PCM.peak(chunk))
                    let buffer = try PCM.sampleBuffer(
                        chunk, format: format, frameOffset: frames, sampleRate: source.sampleRate)
                    guard input.append(buffer) else {
                        throw MediaError(errorPrefix(writer.error?.localizedDescription ?? "The audio encoder stopped."))
                    }
                    frames += Int64(chunk.count)
                    return true
                }
                if !more { return finish() }
            } catch {
                return fail(flag.isCancelled ? CancellationError() : error)
            }
        }
    }

    private func finish() {
        guard !done, let input, let writer else { return }
        done = true
        input.markAsFinished()
        if frames == 0 {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            return resume(.failure(MediaError(errorPrefix("The audio track is empty."))))
        }
        writer.finishWriting { [self] in queue.async { [self] in didFinishWriting() } }
    }

    private func didFinishWriting() {
        if flag.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            resume(.failure(CancellationError()))
        } else if writer?.status == .completed {
            resume(.success(Result(frames: frames, peak: peak)))
        } else {
            try? FileManager.default.removeItem(at: outputURL)
            let detail = writer?.error?.localizedDescription ?? "The audio writer failed."
            resume(.failure(MediaError(errorPrefix(detail))))
        }
    }

    private func fail(_ error: any Error) {
        guard !done else { return }
        done = true
        input?.markAsFinished()
        writer?.cancelWriting()
        source.cancel()
        try? FileManager.default.removeItem(at: outputURL)
        resume(.failure(error))
    }

    private func resume(_ result: Swift.Result<Result, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
