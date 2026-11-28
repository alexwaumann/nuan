import Foundation
import TranslateCore

/// User-facing media wording. Copied word for word from the server (`server/src/http/app.ts`,
/// `server/src/pipeline/index.ts`, `server/src/media/ffmpeg.ts`, `server/src/providers/gemini.ts`)
/// plus the two iOS-only messages from ios/PLAN.md.
public enum MediaMessages {
    /// `probe` could not read the file.
    public static let unreadable = "Could not read this file as audio or video (unsupported or corrupt format)."
    /// A video without an audio track.
    public static let videoWithoutAudio = "This video has no audio track, so there is nothing to translate."
    /// Neither audio nor video.
    public static let noAudioTrack = "This file has no audio track."
    /// Peak below the silence threshold.
    public static let silent =
        "The audio track is silent. If this is a screen recording, make sure the app's sound was playing and not muted."
    /// Estimated request body over the model's limit.
    public static let tooLarge = "Request too large for the model (over 20 MB). Try a shorter recording."
    /// Prefix the pipeline puts in front of extraction failures.
    public static func extractionFailed(_ detail: String) -> String { "Could not extract audio: \(detail)" }
    /// Ogg/Opus that AVFoundation cannot read: sent to the model as-is, no in-app playback.
    public static let playbackUnavailable = "Playback isn't available for this format."
    /// WebM / Matroska audio.
    public static let unsupportedFormat = "This audio format isn't supported. Share it as m4a, mp3 or a video."
}

/// Limits shared by the media helpers and the pipeline.
public enum MediaLimits {
    /// Peak below this (dBFS) means the track is effectively silent (server `SILENCE_DB`).
    public static let silenceThresholdDB: Double = -70
    /// Largest request body the model accepts (server `MAX_REQUEST_BYTES`, 19.5 MiB).
    public static let maxRequestBytes = 20_447_232
    /// Allowance for everything in a request besides the audio: JSON envelope, system prompt, context.
    /// Generous on purpose; the Gemini client still checks the real body size.
    public static let defaultRequestOverheadBytes = 256 * 1024
    /// Recorder cap.
    public static let maxRecordingSeconds: TimeInterval = 600

    /// Size of the request body when `audioByteCount` bytes of audio are inlined as base64.
    public static func estimatedRequestBytes(
        audioByteCount: Int, overheadBytes: Int = defaultRequestOverheadBytes
    ) -> Int {
        4 * ((audioByteCount + 2) / 3) + overheadBytes
    }

    /// Same, for an audio file on disk.
    public static func estimatedRequestBytes(
        audioFile: URL, overheadBytes: Int = defaultRequestOverheadBytes
    ) throws -> Int {
        let size = try audioFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return estimatedRequestBytes(audioByteCount: size, overheadBytes: overheadBytes)
    }

    /// Throws the server's "too large" message when the estimated body is over the limit.
    public static func checkRequestSize(
        audioByteCount: Int, overheadBytes: Int = defaultRequestOverheadBytes
    ) throws(MediaError) {
        if estimatedRequestBytes(audioByteCount: audioByteCount, overheadBytes: overheadBytes) > maxRequestBytes {
            throw MediaError(MediaMessages.tooLarge)
        }
    }

    /// Throws the server's "too large" message when the file would make the body too large.
    public static func checkRequestSize(
        audioFile: URL, overheadBytes: Int = defaultRequestOverheadBytes
    ) throws {
        let size = try audioFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try checkRequestSize(audioByteCount: size, overheadBytes: overheadBytes)
    }

    /// Throws the server's silent-track message when `peakDBFS` is below -70 dBFS.
    public static func checkNotSilent(peakDBFS: Double) throws(MediaError) {
        if peakDBFS < silenceThresholdDB { throw MediaError(MediaMessages.silent) }
    }
}
