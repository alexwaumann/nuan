import Accelerate
import AVFoundation
import Foundation
import TranslateCore

/// Result of `AudioExtractor.extract`.
public struct AudioExtraction: Sendable, Equatable {
    public var outputURL: URL
    /// Seconds of audio written (sample count / sample rate).
    public var durationSeconds: Double
    /// Peak level in dBFS of the mono mix, `-infinity` for digital silence.
    public var peakDBFS: Double
    /// Size of the .m4a on disk.
    public var byteCount: Int

    public init(outputURL: URL, durationSeconds: Double, peakDBFS: Double, byteCount: Int) {
        self.outputURL = outputURL
        self.durationSeconds = durationSeconds
        self.peakDBFS = peakDBFS
        self.byteCount = byteCount
    }

    /// Below -70 dBFS.
    public var isSilent: Bool { peakDBFS < MediaLimits.silenceThresholdDB }

    /// Throws `MediaMessages.silent` when the track is effectively silent.
    public func checkNotSilent() throws(MediaError) {
        try MediaLimits.checkNotSilent(peakDBFS: peakDBFS)
    }
}

/// Port of `extractAudio` + `maxVolumeDb`: best audio track -> mono 24 kHz AAC 48 kbps .m4a, with the
/// peak measured in the same pass. Streams one buffer at a time.
public enum AudioExtractor {
    public static let sampleRate: Double = 24_000
    public static let bitRate = 48_000

    /// Extracts the best audio track of `input` into `output` (.m4a, replaced if present).
    /// Failures throw `MediaError` with "Could not extract audio: ..." (the pipeline's wording);
    /// cancellation throws `CancellationError` and removes the partial output. The input is not deleted.
    public static func extract(from input: URL, to output: URL) async throws -> AudioExtraction {
        let asset = AVURLAsset(url: input)
        let track: AVAssetTrack
        do {
            guard let best = try await bestAudioTrack(of: asset) else {
                throw MediaError(MediaMessages.extractionFailed("no audio track"))
            }
            track = best
        } catch let error as MediaError {
            throw error
        } catch {
            throw MediaError(MediaMessages.extractionFailed(error.localizedDescription))
        }
        try Task.checkCancellation()
        let channels = try await channelCount(of: track)
        let source = try AssetMonoSource(asset: asset, track: track, channels: channels, sampleRate: sampleRate)
        let job = AACEncodeJob(
            source: source, outputURL: output, bitRate: bitRate, errorPrefix: MediaMessages.extractionFailed)
        let result = try await job.run()
        let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return AudioExtraction(
            outputURL: output,
            durationSeconds: Double(result.frames) / sampleRate,
            peakDBFS: PCM.dbfs(result.peak),
            byteCount: size
        )
    }

    /// Like ffmpeg's default stream selection: enabled tracks first, then most channels, then highest bitrate.
    static func bestAudioTrack(of asset: AVAsset) async throws -> AVAssetTrack? {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var best: (track: AVAssetTrack, key: (Int, Int, Float))?
        for track in tracks {
            let (enabled, rate) = try await track.load(.isEnabled, .estimatedDataRate)
            let key = (enabled ? 1 : 0, try await channelCount(of: track), rate)
            if let current = best, current.key >= key { continue }
            best = (track, key)
        }
        return best?.track
    }

    static func channelCount(of track: AVAssetTrack) async throws -> Int {
        let formats = try await track.load(.formatDescriptions)
        let channels = formats.compactMap { $0.audioStreamBasicDescription.map { Int($0.mChannelsPerFrame) } }.max()
        return max(1, channels ?? 1)
    }

    /// True when AVFoundation can decode at least one buffer of the asset's best audio track.
    static func canDecodeAudio(of asset: AVAsset) async -> Bool {
        guard let track = try? await bestAudioTrack(of: asset),
            let channels = try? await channelCount(of: track),
            let source = try? AssetMonoSource(asset: asset, track: track, channels: channels, sampleRate: sampleRate)
        else { return false }
        defer { source.cancel() }
        do {
            while let chunk = try source.nextChunk() {
                if !chunk.isEmpty { return true }
            }
        } catch {}
        return false
    }
}

/// Decodes one audio track to Float32 at a fixed rate and mixes it down to mono.
final class AssetMonoSource: MonoChunkSource, @unchecked Sendable {
    let sampleRate: Double
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let channels: Int
    private let interleaved = FloatScratch()
    private let mono = FloatScratch()

    init(asset: AVAsset, track: AVAssetTrack, channels sourceChannels: Int, sampleRate: Double) throws {
        self.sampleRate = sampleRate
        // Ask the decoder for at most stereo (it downmixes surround with proper layouts); the final
        // stereo -> mono average is ours, so both channels count like ffmpeg's `-ac 1`.
        channels = min(sourceChannels, 2)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        let settings: [String: any Sendable] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
        ]
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MediaError(MediaMessages.extractionFailed(error.localizedDescription))
        }
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw MediaError(MediaMessages.extractionFailed("the audio track cannot be decoded"))
        }
        reader.add(output)
        guard reader.startReading() else {
            throw MediaError(
                MediaMessages.extractionFailed(reader.error?.localizedDescription ?? "the file could not be read"))
        }
    }

    func nextChunk() throws -> UnsafeBufferPointer<Float>? {
        guard let buffer = output.copyNextSampleBuffer() else {
            switch reader.status {
            case .failed:
                throw MediaError(
                    MediaMessages.extractionFailed(reader.error?.localizedDescription ?? "decoding failed"))
            case .cancelled:
                throw CancellationError()
            default:
                return nil
            }
        }
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return UnsafeBufferPointer(start: nil, count: 0) }
        let bytes = CMBlockBufferGetDataLength(block)
        let floats = bytes / MemoryLayout<Float>.size
        let frames = floats / channels
        guard frames > 0 else { return UnsafeBufferPointer(start: nil, count: 0) }
        interleaved.reserve(floats)
        let status = CMBlockBufferCopyDataBytes(
            block, atOffset: 0, dataLength: floats * MemoryLayout<Float>.size, destination: interleaved.pointer)
        guard status == noErr else { throw MediaError(MediaMessages.extractionFailed("could not read decoded audio")) }
        if channels == 1 {
            return UnsafeBufferPointer(start: interleaved.pointer, count: frames)
        }
        mono.reserve(frames)
        PCM.downmix(interleaved.pointer, channels: channels, frames: frames, into: mono.pointer)
        return UnsafeBufferPointer(start: mono.pointer, count: frames)
    }

    func cancel() {
        if reader.status == .reading { reader.cancelReading() }
    }
}
