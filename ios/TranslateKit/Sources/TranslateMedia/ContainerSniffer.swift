import Foundation

/// Containers recognised from their first bytes, for formats AVFoundation may not read.
public enum SniffedContainer: Sendable, Equatable {
    /// Ogg with Opus inside (WhatsApp voice notes).
    case oggOpus
    /// Ogg with something else (Vorbis, FLAC, ...).
    case ogg
    /// WebM or Matroska (EBML).
    case matroska
    case other
}

enum ContainerSniffer {
    static func sniff(_ url: URL) -> SniffedContainer {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .other }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64), head.count >= 4 else { return .other }
        let bytes = [UInt8](head)
        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return .matroska }
        if bytes.starts(with: Array("OggS".utf8)) {
            // The first page carries the codec id packet right after the segment table.
            if bytes.count > 27 {
                let segments = Int(bytes[26])
                let start = 27 + segments
                if bytes.count >= start + 8, bytes[start..<(start + 8)].elementsEqual("OpusHead".utf8) {
                    return .oggOpus
                }
            }
            return .ogg
        }
        return .other
    }

    /// Duration of an Ogg Opus or Vorbis stream from the last page's granule position.
    /// Reads only the first and last few KB. Nil when it cannot tell.
    static func oggDuration(_ url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 512) else { return nil }
        let first = [UInt8](head)
        guard first.count > 27, first.starts(with: Array("OggS".utf8)) else { return nil }
        let packet = 27 + Int(first[26])
        var rate: Double
        var preSkip: Double = 0
        if first.count >= packet + 12, first[packet..<(packet + 8)].elementsEqual("OpusHead".utf8) {
            rate = 48_000
            preSkip = Double(UInt16(first[packet + 10]) | UInt16(first[packet + 11]) << 8)
        } else if first.count >= packet + 16, first[packet] == 1,
            first[(packet + 1)..<(packet + 7)].elementsEqual("vorbis".utf8)
        {
            rate = Double(readLE32(first, packet + 12))
        } else {
            return nil
        }
        guard rate > 0, let end = try? handle.seekToEnd() else { return nil }
        let tailLength = min(end, 65_536)
        try? handle.seek(toOffset: end - tailLength)
        guard let tailData = try? handle.read(upToCount: Int(tailLength)) else { return nil }
        let tail = [UInt8](tailData)
        let magic = Array("OggS".utf8)
        var i = tail.count - 27
        while i >= 0 {
            if tail[i] == magic[0], tail[i + 1] == magic[1], tail[i + 2] == magic[2], tail[i + 3] == magic[3] {
                var granule: UInt64 = 0
                for b in 0..<8 { granule |= UInt64(tail[i + 6 + b]) << (8 * UInt64(b)) }
                if granule != UInt64.max {
                    return max(0, (Double(granule) - preSkip) / rate)
                }
            }
            i -= 1
        }
        return nil
    }

    private static func readLE32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
