import Accelerate
import AVFoundation
import CoreGraphics
import Foundation
import TranslateCore

/// Waveform still matching ffmpeg's `showwavespic=s=600x220:scale=sqrt:draw=full` (default `filter=average`):
/// each column is the mean absolute sample over `total / width` consecutive samples, drawn as a bar
/// centered vertically with height `sqrt(mean) * height`, fully opaque, on a transparent background.
public enum WaveformRenderer {
    public static let width = 600
    public static let height = 220
    /// #F4A261
    public static let color = CGColor(srgbRed: 0xF4 / 255, green: 0xA2 / 255, blue: 0x61 / 255, alpha: 1)

    /// Per-column mean absolute amplitude (0...1, full scale 1) of the file's mono mix. Streams the
    /// decode; `columns` floats are all that is kept.
    public static func levels(of url: URL, columns: Int = width) async throws -> [Float] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await AudioExtractor.bestAudioTrack(of: asset) else {
            throw MediaError(MediaMessages.noAudioTrack)
        }
        let channels = try await AudioExtractor.channelCount(of: track)
        let duration = try await asset.load(.duration)
        let rate = AudioExtractor.sampleRate
        let estimatedTotal = duration.isNumeric ? Int((duration.seconds * rate).rounded()) : 0
        let source = try AssetMonoSource(asset: asset, track: track, channels: channels, sampleRate: rate)
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    var accumulator = LevelAccumulator(columns: columns, totalSamples: estimatedTotal)
                    do {
                        while true {
                            if flag.isCancelled { throw CancellationError() }
                            let more = try autoreleasepool { () throws -> Bool in
                                guard let chunk = try source.nextChunk() else { return false }
                                accumulator.add(chunk)
                                return true
                            }
                            if !more { break }
                        }
                        continuation.resume(returning: accumulator.levels)
                    } catch {
                        source.cancel()
                        continuation.resume(throwing: flag.isCancelled ? CancellationError() : error)
                    }
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    /// The 600x220 waveform on a transparent background.
    public static func image(levels: [Float], width: Int = width, height: Int = height, color: CGColor = color)
        -> CGImage?
    {
        guard let context = makeContext(width: width, height: height) else { return nil }
        draw(levels: levels, in: context, origin: .zero, height: height, color: color)
        return context.makeImage()
    }

    /// Decodes `url` and renders its waveform still.
    public static func waveformImage(for url: URL) async throws -> CGImage {
        let levels = try await levels(of: url)
        guard let image = image(levels: levels) else { throw MediaError("Could not draw the waveform.") }
        return image
    }

    /// Bar height in pixels for one column, as ffmpeg computes it (`get_sqrt_h2` on an int16 mean).
    static func barHeight(level: Float, height: Int) -> Int {
        let sample = min(32_767, Int(abs(level) * 32_768))
        let h = Int(sqrt(Double(sample)) * Double(height) / sqrt(32_767))
        return min(max(h, 0), height)
    }

    /// Draws columns into a context whose y axis points down (see `makeContext`), with the top-left
    /// of the waveform area at `origin`.
    static func draw(levels: [Float], in context: CGContext, origin: CGPoint, height: Int, color: CGColor) {
        context.setFillColor(color)
        for (x, level) in levels.enumerated() {
            let h = barHeight(level: level, height: height)
            guard h > 0 else { continue }
            let start = (height - h) / 2
            context.fill(CGRect(x: origin.x + CGFloat(x), y: origin.y + CGFloat(start), width: 1, height: CGFloat(h)))
        }
    }

    /// sRGB premultiplied BGRA bitmap with a top-left origin.
    static func makeContext(width: Int, height: Int, data: UnsafeMutableRawPointer? = nil, bytesPerRow: Int = 0)
        -> CGContext?
    {
        guard
            let context = CGContext(
                data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setShouldAntialias(false)
        context.interpolationQuality = .none
        return context
    }
}

/// showwavespic's column split: `perColumn = total / columns` consecutive samples each, the remainder
/// is not drawn. Keeps only per-column sums.
struct LevelAccumulator {
    let columns: Int
    let perColumn: Int
    private var sums: [Double]
    private var index = 0

    init(columns: Int, totalSamples: Int) {
        self.columns = columns
        perColumn = max(1, totalSamples / max(columns, 1))
        sums = Array(repeating: 0, count: columns)
    }

    mutating func add(_ chunk: UnsafeBufferPointer<Float>) {
        guard let base = chunk.baseAddress else { return }
        var offset = 0
        while offset < chunk.count {
            let column = index / perColumn
            if column >= columns { return }
            let inColumn = perColumn - index % perColumn
            let n = min(inColumn, chunk.count - offset)
            var sum: Float = 0
            vDSP_svemg(base + offset, 1, &sum, vDSP_Length(n))
            sums[column] += Double(sum)
            index += n
            offset += n
        }
    }

    var levels: [Float] {
        sums.map { Float($0 / Double(perColumn)) }
    }
}
