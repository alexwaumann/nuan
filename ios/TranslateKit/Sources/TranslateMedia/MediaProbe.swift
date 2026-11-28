import AVFoundation
import Foundation
import TranslateCore

/// How the pipeline should get audio out of a probed file.
public enum AudioRoute: Sendable, Equatable {
    /// AVFoundation can decode it: run `AudioExtractor`.
    case extract
    /// AVFoundation cannot decode it but the model can (Ogg/Opus voice notes): send the original
    /// bytes as `mimeType`, skip the silence check, and show `MediaMessages.playbackUnavailable`.
    case passthrough(mimeType: String)
}

public struct MediaProbeResult: Sendable, Equatable {
    public var hasAudio: Bool
    /// A real video track (cover art / attached pictures do not count).
    public var hasVideo: Bool
    public var durationSeconds: Double?
    public var route: AudioRoute

    public init(hasAudio: Bool, hasVideo: Bool, durationSeconds: Double?, route: AudioRoute = .extract) {
        self.hasAudio = hasAudio
        self.hasVideo = hasVideo
        self.durationSeconds = durationSeconds
        self.route = route
    }

    /// Throws the server's wording when there is nothing to translate.
    public func requireAudio() throws(MediaError) {
        if !hasAudio {
            throw MediaError(hasVideo ? MediaMessages.videoWithoutAudio : MediaMessages.noAudioTrack)
        }
    }
}

public enum MediaProbe {
    /// Decides audio / video / neither (port of `probe` in server/src/media/ffmpeg.ts).
    /// Unreadable files throw `MediaError(MediaMessages.unreadable)`; WebM/Matroska that AVFoundation
    /// cannot decode throws `MediaError(MediaMessages.unsupportedFormat)`.
    public static func probe(_ url: URL) async throws -> MediaProbeResult {
        let sniffed = ContainerSniffer.sniff(url)
        let result = try? await probeWithAVFoundation(url, verifyDecode: sniffed != .other)
        if let result, result.hasAudio || sniffed == .other {
            return result
        }
        switch sniffed {
        case .oggOpus, .ogg:
            return MediaProbeResult(
                hasAudio: true, hasVideo: false, durationSeconds: ContainerSniffer.oggDuration(url),
                route: .passthrough(mimeType: "audio/ogg")
            )
        case .matroska:
            throw MediaError(MediaMessages.unsupportedFormat)
        case .other:
            throw MediaError(MediaMessages.unreadable)
        }
    }

    private static func probeWithAVFoundation(_ url: URL, verifyDecode: Bool) async throws -> MediaProbeResult {
        // No options on purpose: passing AVURLAssetPreferPreciseDurationAndTimingKey: false explicitly makes
        // track loading fail for WAV files on macOS 27 (OSStatus -17770); false is the default anyway.
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        guard !tracks.isEmpty else { throw MediaError(MediaMessages.unreadable) }
        var hasAudio = false
        var hasVideo = false
        for track in tracks {
            switch track.mediaType {
            case .audio:
                hasAudio = true
            case .video:
                if try await isRealVideo(track) { hasVideo = true }
            default:
                break
            }
        }
        if hasAudio, verifyDecode {
            hasAudio = await AudioExtractor.canDecodeAudio(of: asset)
        }
        let duration = try await asset.load(.duration)
        let seconds = duration.isNumeric && duration.seconds > 0 ? duration.seconds : nil
        return MediaProbeResult(hasAudio: hasAudio, hasVideo: hasVideo, durationSeconds: seconds)
    }

    /// Cover art comes through as a still-image video track (JPEG/PNG, at most a frame or two).
    private static func isRealVideo(_ track: AVAssetTrack) async throws -> Bool {
        let formats = try await track.load(.formatDescriptions)
        let stillCodecs: Set<FourCharCode> = [
            kCMVideoCodecType_JPEG, kCMVideoCodecType_JPEG_OpenDML, fourCC("png "), fourCC("gif "), fourCC("tiff"),
            fourCC("bmp "),
        ]
        if formats.contains(where: { stillCodecs.contains($0.mediaSubType.rawValue) }) {
            let (range, rate) = try await track.load(.timeRange, .nominalFrameRate)
            // Motion JPEG is real video: many frames over a real duration.
            let frames = Double(rate) * range.duration.seconds
            return frames >= 3
        }
        return true
    }
}

func fourCC(_ s: String) -> FourCharCode {
    s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
}
