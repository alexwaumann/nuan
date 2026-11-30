import Foundation
import Testing

@testable import NuanServer

@Suite struct AudioProbeTests {
    static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let size = UInt32(8 + payload.count)
        return withUnsafeBytes(of: size.bigEndian, Array.init) + Array(type.utf8) + payload
    }

    static func be32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }

    @Test func mp4DurationFromMvhd() {
        // version 0: flags, creation, modification, timescale 1000, duration 12_500
        let header: [UInt8] = [0, 0, 0, 0] + Self.be32(0) + Self.be32(0) + Self.be32(1000) + Self.be32(12_500)
        let mvhd = Self.box("mvhd", header + [UInt8](repeating: 0, count: 80))
        let file = Self.box("ftyp", Array("M4A ".utf8) + [0, 0, 0, 0]) + Self.box("moov", mvhd) + Self.box("mdat", [1, 2, 3])
        #expect(AudioProbe.duration(Data(file), format: .mp4) == 12.5)
        #expect(AudioProbe.duration(Data(Self.box("ftyp", [0, 0, 0, 0])), format: .mp4) == nil)
    }

    static func oggPage(granule: UInt64, payload: [UInt8]) -> [UInt8] {
        var page = Array("OggS".utf8) + [0, 0] + withUnsafeBytes(of: granule.littleEndian, Array.init)
        page += [UInt8](repeating: 0, count: 12)  // serial, sequence, checksum
        page += [1, UInt8(payload.count)]
        return page + payload
    }

    @Test func opusDurationFromTheLastGranule() {
        var head = Array("OpusHead".utf8) + [1, 1]
        head += withUnsafeBytes(of: UInt16(312).littleEndian, Array.init)  // pre-skip
        head += [UInt8](repeating: 0, count: 9)
        let file = Self.oggPage(granule: 0, payload: head) + Self.oggPage(granule: 48_000 * 3 + 312, payload: [9, 9, 9])
        #expect(AudioProbe.duration(Data(file), format: .ogg) == 3)
    }

    @Test func wavDuration() {
        #expect(AudioProbe.duration(Samples.wav(seconds: 2.5, marker: nil), format: .wav) == 2.5)
    }

    @Test func mimeTypes() {
        #expect(AudioProbe.format(mimeType: "audio/x-m4a") == .mp4)
        #expect(AudioProbe.format(mimeType: "audio/ogg; codecs=opus") == .ogg)
        #expect(AudioProbe.format(mimeType: "audio/mpeg") == nil)
    }
}
