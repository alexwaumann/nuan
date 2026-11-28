import Foundation
import TranslateCore

/// Audio ready for the model after ingest.
public enum PreparedAudio: Sendable, Equatable {
    /// Compact mono AAC written by `AudioExtractor`; run `checkNotSilent()` after storing it.
    case extracted(AudioExtraction)
    /// The original file, sent as-is (Ogg that AVFoundation cannot decode on this OS). No silence
    /// check, no in-app playback (`MediaMessages.playbackUnavailable`).
    case passthrough(AudioInput, durationSeconds: Double?)

    /// What to send to the model.
    public var audioInput: AudioInput {
        switch self {
        case .extracted(let extraction): AudioInput(fileURL: extraction.outputURL, mimeType: "audio/mp4")
        case .passthrough(let input, _): input
        }
    }
}

/// Probe -> require audio -> extract (or pass through), in the order the server's ingest uses.
/// The caller deletes the original afterwards (unless it was passed through), stores the result,
/// then applies the silence check and `MediaLimits.checkRequestSize`.
public enum MediaIngest {
    public static func prepare(input: URL, output: URL) async throws -> PreparedAudio {
        let probe = try await MediaProbe.probe(input)
        try probe.requireAudio()
        switch probe.route {
        case .extract:
            return .extracted(try await AudioExtractor.extract(from: input, to: output))
        case .passthrough(let mimeType):
            return .passthrough(AudioInput(fileURL: input, mimeType: mimeType), durationSeconds: probe.durationSeconds)
        }
    }
}
