import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import TranslateCore

/// Port of `audioCard`: a 720x720 H.264 (Main) video of one still (background, box, waveform)
/// with the AAC audio passed through untouched, so chat apps accept it as a video. Unlike the server's
/// 2 fps card it is 30 fps and at least 3 seconds long: Instagram and similar apps reject videos with
/// a frame rate under about 23 fps or shorter than 3 seconds.
public enum AudioCardRenderer {
    public static let size = 720
    public static let framesPerSecond: Int32 = 30
    public static let keyFrameInterval = 30
    /// Shorter clips are held on the still (with silence) up to this length.
    public static let minimumDuration = 3.0
    /// #1E1B2E
    public static let backgroundColor = CGColor(srgbRed: 0x1E / 255, green: 0x1B / 255, blue: 0x2E / 255, alpha: 1)
    /// #2A2540
    public static let boxColor = CGColor(srgbRed: 0x2A / 255, green: 0x25 / 255, blue: 0x40 / 255, alpha: 1)
    /// x 40, y 210 (top-left origin), 640x300.
    public static let boxRect = CGRect(x: 40, y: 210, width: 640, height: 300)
    /// The 600x220 waveform, centered.
    public static let waveformRect = CGRect(
        x: (size - WaveformRenderer.width) / 2, y: (size - WaveformRenderer.height) / 2,
        width: WaveformRenderer.width, height: WaveformRenderer.height)

    public struct Output: Sendable, Equatable {
        public var outputURL: URL
        /// Video length: the audio duration rounded up to a whole frame, at least `minimumDuration`.
        public var durationSeconds: Double
        public var byteCount: Int
    }

    /// Video length for an audio duration: rounded up to a whole frame, never under `minimumDuration`.
    public static func cardDuration(forAudioDuration seconds: Double) -> Double {
        // The small epsilon keeps durations that are already whole frames (e.g. 12.2 s) from gaining one.
        let frames = (seconds * Double(framesPerSecond) - 1e-6).rounded(.up)
        return max(minimumDuration, frames / Double(framesPerSecond))
    }

    /// The full 720x720 frame for the given waveform levels.
    public static func frameImage(levels: [Float]) -> CGImage? {
        guard let context = WaveformRenderer.makeContext(width: size, height: size) else { return nil }
        drawFrame(levels: levels, in: context)
        return context.makeImage()
    }

    /// Renders the card for an AAC audio file (.m4a from `SpeechAudioEncoder` or `AudioExtractor`).
    /// Replaces `output` if present. Cancellation removes the partial file.
    public static func render(audio: URL, to output: URL) async throws -> Output {
        let asset = AVURLAsset(url: audio, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await AudioExtractor.bestAudioTrack(of: asset) else {
            throw MediaError(MediaMessages.noAudioTrack)
        }
        let (formats, timeRange) = try await track.load(.formatDescriptions, .timeRange)
        let assetDuration = try await asset.load(.duration)
        let audioSeconds = assetDuration.isNumeric ? assetDuration.seconds : timeRange.duration.seconds
        guard audioSeconds.isFinite, audioSeconds > 0 else { throw MediaError("The audio is empty.") }
        let levels = try await WaveformRenderer.levels(of: audio)
        try Task.checkCancellation()

        let frameCount = Int64((cardDuration(forAudioDuration: audioSeconds) * Double(framesPerSecond)).rounded())
        let job = CardEncodeJob(
            asset: asset, audioTrack: track, audioFormat: formats.first, levels: levels, frameCount: frameCount,
            outputURL: output)
        try await job.run()
        let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Output(
            outputURL: output, durationSeconds: Double(frameCount) / Double(framesPerSecond), byteCount: size)
    }

    static func drawFrame(levels: [Float], in context: CGContext) {
        context.setFillColor(backgroundColor)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(boxColor)
        context.fill(boxRect)
        WaveformRenderer.draw(
            levels: levels, in: context, origin: waveformRect.origin, height: WaveformRenderer.height,
            color: WaveformRenderer.color)
    }

    static func videoSettings() -> [String: any Sendable] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size,
            AVVideoHeightKey: size,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: keyFrameInterval,
                AVVideoExpectedSourceFrameRateKey: Int(framesPerSecond),
                AVVideoAverageBitRateKey: 400_000,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: any Sendable],
        ]
    }
}

extension Int64 {
    fileprivate func clamped(to range: PartialRangeFrom<Int64>) -> Int64 { Swift.max(self, range.lowerBound) }
}

/// Writes the still frames and the passed-through audio with two writer inputs on one queue.
final class CardEncodeJob: @unchecked Sendable {
    private let asset: AVAsset
    private let audioTrack: AVAssetTrack
    private let audioFormat: CMFormatDescription?
    private let levels: [Float]
    private let frameCount: Int64
    private let outputURL: URL
    private let flag = CancelFlag()
    private let queue = DispatchQueue(label: "TranslateMedia.audio-card")

    private var writer: AVAssetWriter?
    private var reader: AVAssetReader?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var audioOutput: AVAssetReaderTrackOutput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var pixelBuffer: CVPixelBuffer?
    private var framesWritten: Int64 = 0
    private var videoDone = false
    private var audioDone = false
    private var finished = false
    private var continuation: CheckedContinuation<Void, any Error>?

    init(
        asset: AVAsset, audioTrack: AVAssetTrack, audioFormat: CMFormatDescription?, levels: [Float],
        frameCount: Int64, outputURL: URL
    ) {
        self.asset = asset
        self.audioTrack = audioTrack
        self.audioFormat = audioFormat
        self.levels = levels
        self.frameCount = frameCount
        self.outputURL = outputURL
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    private func start(_ continuation: CheckedContinuation<Void, any Error>) {
        self.continuation = continuation
        do {
            try? FileManager.default.removeItem(at: outputURL)
            let reader = try AVAssetReader(asset: asset)
            let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            audioOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(audioOutput) else { throw MediaError("Could not read the audio for the card.") }
            reader.add(audioOutput)

            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: AudioCardRenderer.videoSettings())
            videoInput.expectsMediaDataInRealTime = false
            let side = AudioCardRenderer.size
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: side,
                    kCVPixelBufferHeightKey as String: side,
                ])
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
            audioInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
                throw MediaError("Could not set up the card video.")
            }
            writer.add(videoInput)
            writer.add(audioInput)

            guard reader.startReading() else {
                throw MediaError(reader.error?.localizedDescription ?? "Could not read the audio for the card.")
            }
            guard writer.startWriting() else {
                throw MediaError(writer.error?.localizedDescription ?? "Could not start the card video.")
            }
            writer.startSession(atSourceTime: .zero)

            self.reader = reader
            self.writer = writer
            self.videoInput = videoInput
            self.audioInput = audioInput
            self.audioOutput = audioOutput
            self.adaptor = adaptor
            pixelBuffer = try makeFrame()

            flag.onCancel { [weak self] in
                guard let self else { return }
                queue.async { self.fail(CancellationError()) }
            }
            videoInput.requestMediaDataWhenReady(on: queue) { [self] in pumpVideo() }
            audioInput.requestMediaDataWhenReady(on: queue) { [self] in pumpAudio() }
        } catch {
            fail(error)
        }
    }

    private func makeFrame() throws -> CVPixelBuffer {
        let side = AudioCardRenderer.size
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw MediaError("Could not allocate the card frame.") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard
            let context = WaveformRenderer.makeContext(
                width: side, height: side, data: CVPixelBufferGetBaseAddress(buffer),
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        else { throw MediaError("Could not draw the card frame.") }
        AudioCardRenderer.drawFrame(levels: levels, in: context)
        return buffer
    }

    private func pumpVideo() {
        guard !finished, !videoDone, let videoInput, let adaptor, let pixelBuffer else { return }
        while videoInput.isReadyForMoreMediaData {
            if framesWritten >= frameCount {
                videoDone = true
                videoInput.markAsFinished()
                return finishIfDone()
            }
            let time = CMTime(value: framesWritten, timescale: AudioCardRenderer.framesPerSecond)
            guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
                return fail(MediaError(writer?.error?.localizedDescription ?? "Could not encode the card video."))
            }
            framesWritten += 1
        }
    }

    private func pumpAudio() {
        guard !finished, !audioDone, let audioInput, let audioOutput, let reader else { return }
        while audioInput.isReadyForMoreMediaData {
            let ok: Bool = autoreleasepool {
                guard let sample = audioOutput.copyNextSampleBuffer() else {
                    if reader.status == .failed {
                        fail(MediaError(reader.error?.localizedDescription ?? "Could not read the audio for the card."))
                        return false
                    }
                    audioDone = true
                    audioInput.markAsFinished()
                    finishIfDone()
                    return false
                }
                guard audioInput.append(sample) else {
                    fail(MediaError(writer?.error?.localizedDescription ?? "Could not write the card audio."))
                    return false
                }
                return true
            }
            if !ok { return }
        }
    }

    private func finishIfDone() {
        guard videoDone, audioDone, !finished, let writer else { return }
        finished = true
        // The picture lasts exactly frameCount frames, i.e. the audio rounded up to a whole frame.
        writer.endSession(atSourceTime: CMTime(value: frameCount, timescale: AudioCardRenderer.framesPerSecond))
        writer.finishWriting { [self] in queue.async { [self] in didFinishWriting() } }
    }

    private func didFinishWriting() {
        if flag.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            resume(.failure(CancellationError()))
        } else if writer?.status == .completed {
            resume(.success(()))
        } else {
            try? FileManager.default.removeItem(at: outputURL)
            resume(.failure(MediaError(writer?.error?.localizedDescription ?? "Could not write the card video.")))
        }
    }

    private func fail(_ error: any Error) {
        guard !finished else { return }
        finished = true
        reader?.cancelReading()
        writer?.cancelWriting()
        try? FileManager.default.removeItem(at: outputURL)
        resume(.failure(error))
    }

    private func resume(_ result: Result<Void, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
