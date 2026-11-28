import AVFoundation
import Foundation

/// Builds Ogg files in test code: Opus packets from Apple's encoder muxed per RFC 7845, or a stream
/// with an id header AVFoundation does not know.
enum OggWriter {
    /// A WhatsApp-style voice note: mono Opus at 48 kHz in Ogg. Nil when this OS has no Opus encoder.
    static func opusVoiceNote(seconds: Double, frequency: Double = 440, amplitude: Float = 0.5) throws -> Data? {
        let rate = 48_000.0
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        else { return nil }
        var opusDesc = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &opusDesc),
            let converter = AVAudioConverter(from: pcm, to: opus)
        else { return nil }

        let total = Int(seconds * rate)
        var produced = 0
        var packets: [Data] = []
        let chunk = 960
        var finished = false
        while !finished {
            let out = AVAudioCompressedBuffer(
                format: opus, packetCapacity: 16, maximumPacketSize: max(converter.maximumOutputPacketSize, 1500))
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if produced >= total {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                let n = min(chunk, total - produced)
                let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(n))!
                buffer.frameLength = AVAudioFrameCount(n)
                let data = buffer.floatChannelData![0]
                for i in 0..<n {
                    data[i] = amplitude * Float(sin(2 * Double.pi * frequency * Double(produced + i) / rate))
                }
                produced += n
                inputStatus.pointee = .haveData
                return buffer
            }
            if let error { throw error }
            for i in 0..<Int(out.packetCount) {
                let desc = out.packetDescriptions![i]
                packets.append(Data(bytes: out.data + Int(desc.mStartOffset), count: Int(desc.mDataByteSize)))
            }
            if status == .endOfStream || status == .error || (out.packetCount == 0 && produced >= total) {
                finished = true
            }
        }
        guard !packets.isEmpty else { return nil }
        return mux(opusPackets: packets, samplesPerPacket: 960, preSkip: 312)
    }

    /// Opus id + comment headers, then audio pages (RFC 7845).
    static func mux(opusPackets: [Data], samplesPerPacket: Int, preSkip: Int) -> Data {
        var head = Data("OpusHead".utf8)
        head.append(1)  // version
        head.append(1)  // channels
        head.append(le16(preSkip))
        head.append(le32(48_000))
        head.append(le16(0))  // gain
        head.append(0)  // mapping family
        var tags = Data("OpusTags".utf8)
        let vendor = Data("TranslateMediaTests".utf8)
        tags.append(le32(vendor.count))
        tags.append(vendor)
        tags.append(le32(0))

        var out = Data()
        var sequence: UInt32 = 0
        out.append(page(packets: [head], granule: 0, sequence: &sequence, flags: 0x02))
        out.append(page(packets: [tags], granule: 0, sequence: &sequence, flags: 0))
        var granule = UInt64(preSkip)
        let perPage = 50
        var index = 0
        while index < opusPackets.count {
            let slice = Array(opusPackets[index..<min(index + perPage, opusPackets.count)])
            index += slice.count
            granule += UInt64(slice.count * samplesPerPacket)
            out.append(
                page(packets: slice, granule: granule, sequence: &sequence, flags: index >= opusPackets.count ? 0x04 : 0))
        }
        return out
    }

    /// An Ogg stream whose codec AVFoundation does not support (exercises the passthrough route).
    static func unknownCodec() -> Data {
        var sequence: UInt32 = 0
        var data = page(packets: [Data("XyzzyHead-unknown-codec".utf8)], granule: 0, sequence: &sequence, flags: 0x02)
        data.append(page(packets: [Data(repeating: 0x5A, count: 400)], granule: 48_000, sequence: &sequence, flags: 0x04))
        return data
    }

    static func page(packets: [Data], granule: UInt64, sequence: inout UInt32, flags: UInt8) -> Data {
        var lacing: [UInt8] = []
        var body = Data()
        for packet in packets {
            var remaining = packet.count
            while remaining >= 255 {
                lacing.append(255)
                remaining -= 255
            }
            lacing.append(UInt8(remaining))
            body.append(packet)
        }
        precondition(lacing.count <= 255)
        var page = Data("OggS".utf8)
        page.append(0)  // version
        page.append(flags)
        page.append(le64(granule))
        page.append(le32(0x5452_414E))  // serial
        page.append(le32(Int(sequence)))
        page.append(le32(0))  // crc placeholder
        page.append(UInt8(lacing.count))
        page.append(contentsOf: lacing)
        page.append(body)
        let crc = crc32(page)
        page.replaceSubrange(22..<26, with: le32(Int(crc)))
        sequence += 1
        return page
    }

    private static let table: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = (r & 0x8000_0000) != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data { crc = (crc << 8) ^ table[Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)] }
        return crc
    }

    private static func le16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
    private static func le32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { Data($0) } }
    private static func le64(_ v: UInt64) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}
