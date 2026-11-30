import Foundation
import TranslateGemini

/// Reads the duration of an uploaded audio file from its container headers, without decoding (no
/// media frameworks on Linux). Supports what the app sends: MP4/M4A (`mvhd`), Ogg (Opus or Vorbis,
/// last granule position) and WAV.
enum AudioProbe {
    enum Format: String {
        case mp4, ogg, wav

        /// The mime type sent to Gemini.
        var mimeType: String {
            switch self {
            case .mp4: "audio/mp4"
            case .ogg: "audio/ogg"
            case .wav: "audio/wav"
            }
        }
    }

    /// The format a declared mime type stands for, or nil when unsupported.
    static func format(mimeType: String) -> Format? {
        let base = mimeType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        switch base {
        case "audio/mp4", "audio/m4a", "audio/x-m4a", "audio/aac-mp4", "video/mp4": return .mp4
        case "audio/ogg", "audio/opus", "application/ogg": return .ogg
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return .wav
        default: return nil
        }
    }

    /// Seconds, or nil when the file is not readable as `format`.
    static func duration(_ data: Data, format: Format) -> Double? {
        let bytes = [UInt8](data)
        switch format {
        case .mp4: return mp4Duration(bytes)
        case .ogg: return oggDuration(bytes)
        case .wav: return WAV.durationSeconds(data)
        }
    }

    // MARK: MP4

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt64 {
        UInt64(b[i]) << 24 | UInt64(b[i + 1]) << 16 | UInt64(b[i + 2]) << 8 | UInt64(b[i + 3])
    }

    private static func be64(_ b: [UInt8], _ i: Int) -> UInt64 { be32(b, i) << 32 | be32(b, i + 4) }

    /// Walks the boxes in `start..<end`; returns the range of the first box of `type`'s payload.
    private static func findBox(_ b: [UInt8], _ type: String, in range: Range<Int>) -> Range<Int>? {
        var i = range.lowerBound
        let want = Array(type.utf8)
        while i + 8 <= range.upperBound {
            var size = Int(clamping: be32(b, i))
            var header = 8
            if size == 1 {
                guard i + 16 <= range.upperBound else { return nil }
                size = Int(clamping: be64(b, i + 8))
                header = 16
            } else if size == 0 {
                size = range.upperBound - i
            }
            guard size >= header, i + size <= range.upperBound else { return nil }
            if Array(b[i + 4..<i + 8]) == want { return (i + header)..<(i + size) }
            i += size
        }
        return nil
    }

    static func mp4Duration(_ b: [UInt8]) -> Double? {
        guard let moov = findBox(b, "moov", in: 0..<b.count), let mvhd = findBox(b, "mvhd", in: moov) else { return nil }
        let p = mvhd.lowerBound
        guard mvhd.count >= 20 else { return nil }
        let version = b[p]
        let timescale: UInt64
        let duration: UInt64
        if version == 1 {
            guard mvhd.count >= 32 else { return nil }
            timescale = be32(b, p + 20)
            duration = be64(b, p + 24)
        } else {
            timescale = be32(b, p + 12)
            duration = be32(b, p + 16)
        }
        guard timescale > 0, duration != UInt64(UInt32.max), duration != UInt64.max else { return nil }
        return Double(duration) / Double(timescale)
    }

    // MARK: Ogg

    private static func le(_ b: [UInt8], _ i: Int, _ n: Int) -> UInt64 {
        var v: UInt64 = 0
        for k in 0..<n { v |= UInt64(b[i + k]) << (8 * k) }
        return v
    }

    static func oggDuration(_ b: [UInt8]) -> Double? {
        let capture = Array("OggS".utf8)
        guard b.count >= 28, Array(b[0..<4]) == capture else { return nil }
        // First page: its packet tells the codec and the granule rate.
        let segments = Int(b[26])
        let payload = 27 + segments
        guard payload + 19 <= b.count else { return nil }
        var rate: Double
        var preSkip: UInt64 = 0
        if Array(b[payload..<payload + 8]) == Array("OpusHead".utf8) {
            rate = 48_000
            preSkip = le(b, payload + 10, 2)
        } else if b[payload] == 1, Array(b[payload + 1..<payload + 7]) == Array("vorbis".utf8) {
            guard payload + 16 <= b.count else { return nil }
            rate = Double(le(b, payload + 12, 4))
        } else {
            return nil
        }
        guard rate > 0 else { return nil }
        // Last page with a granule position.
        var i = b.count - 27
        while i >= 0 {
            if b[i] == capture[0], Array(b[i..<i + 4]) == capture {
                let granule = le(b, i + 6, 8)
                if granule != UInt64.max { return Double(granule > preSkip ? granule - preSkip : 0) / rate }
            }
            i -= 1
        }
        return nil
    }
}
