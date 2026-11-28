import Accelerate
import Foundation
import TranslateCore

/// Port of `wavToM4a`: speech output (WAV, or raw 16-bit PCM) -> AAC 64 kbps mono .m4a for sharing.
public enum SpeechAudioEncoder {
    public static let bitRate = 64_000

    public struct Output: Sendable, Equatable {
        public var outputURL: URL
        public var durationSeconds: Double
        public var byteCount: Int
    }

    /// Encodes a WAV file. Streams from disk.
    public static func encode(wavFile: URL, to output: URL) async throws -> Output {
        let bytes = try FileBytes(url: wavFile)
        return try await encode(try PCMReader(wav: bytes), to: output)
    }

    /// Encodes WAV bytes (what `SpeechProvider.synthesize` returns).
    public static func encode(wavData: Data, to output: URL) async throws -> Output {
        try await encode(try PCMReader(wav: DataBytes(data: wavData)), to: output)
    }

    /// Encodes raw signed 16-bit PCM. Gemini labels its output `audio/L16;codec=pcm;rate=24000` but the
    /// bytes are little-endian (the server wraps them as s16le WAV), hence the default.
    public static func encode(
        pcm16 data: Data, sampleRate: Double, channels: Int = 1, littleEndian: Bool = true, to output: URL
    ) async throws -> Output {
        let format = PCMReader.Format(
            encoding: littleEndian ? .int16 : .int16BigEndian, channels: channels, sampleRate: sampleRate)
        let reader = PCMReader(bytes: DataBytes(data: data), format: format, dataOffset: 0, dataLength: data.count)
        return try await encode(reader, to: output)
    }

    /// Dispatches on the MIME type: `audio/wav` (or bytes starting with RIFF) or `audio/L16;rate=N` /
    /// `audio/pcm;rate=N`.
    public static func encode(audio data: Data, mimeType: String, to output: URL) async throws -> Output {
        if data.starts(with: Array("RIFF".utf8)) { return try await encode(wavData: data, to: output) }
        let lower = mimeType.lowercased()
        if lower.hasPrefix("audio/l16") || lower.hasPrefix("audio/pcm") {
            let rate = lower.split(separator: ";").lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("rate=") }
                .flatMap { Double($0.dropFirst(5)) } ?? 24_000
            return try await encode(pcm16: data, sampleRate: rate, to: output)
        }
        return try await encode(wavData: data, to: output)
    }

    private static func encode(_ source: PCMReader, to output: URL) async throws -> Output {
        let job = AACEncodeJob(source: source, outputURL: output, bitRate: bitRate) {
            "Could not encode the speech audio: \($0)"
        }
        let result = try await job.run()
        let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Output(outputURL: output, durationSeconds: Double(result.frames) / source.sampleRate, byteCount: size)
    }
}

// MARK: - Byte access

protocol RandomAccessBytes: AnyObject {
    var count: Int { get }
    func read(offset: Int, count: Int) throws -> Data
}

final class DataBytes: RandomAccessBytes {
    let data: Data
    init(data: Data) { self.data = data }
    var count: Int { data.count }
    func read(offset: Int, count: Int) throws -> Data {
        let start = data.startIndex + min(offset, data.count)
        let end = data.startIndex + min(offset + count, data.count)
        return data[start..<end]
    }
}

final class FileBytes: RandomAccessBytes {
    private let handle: FileHandle
    let count: Int

    init(url: URL) throws {
        do {
            handle = try FileHandle(forReadingFrom: url)
            count = Int(try handle.seekToEnd())
        } catch {
            throw MediaError("Could not read the speech audio: \(error.localizedDescription)")
        }
    }

    deinit { try? handle.close() }

    func read(offset: Int, count: Int) throws -> Data {
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }
}

// MARK: - WAV / PCM reader

/// Reads PCM (WAV or raw) in chunks and mixes to mono Float32.
final class PCMReader: MonoChunkSource, @unchecked Sendable {
    enum Encoding {
        case uint8, int16, int16BigEndian, int24, int32, float32, float64

        var bytesPerSample: Int {
            switch self {
            case .uint8: 1
            case .int16, .int16BigEndian: 2
            case .int24: 3
            case .int32, .float32: 4
            case .float64: 8
            }
        }
    }

    struct Format {
        var encoding: Encoding
        var channels: Int
        var sampleRate: Double
    }

    static let framesPerChunk = 8_192

    let sampleRate: Double
    private let bytes: RandomAccessBytes
    private let format: Format
    private var position: Int
    private let end: Int
    private let interleaved = FloatScratch()
    private let mono = FloatScratch()
    private var raw: UnsafeMutableRawPointer
    private var rawCapacity: Int
    private var cancelled = false

    init(bytes: RandomAccessBytes, format: Format, dataOffset: Int, dataLength: Int) {
        self.bytes = bytes
        self.format = format
        sampleRate = format.sampleRate
        position = dataOffset
        end = min(bytes.count, dataOffset + dataLength)
        rawCapacity = Self.framesPerChunk * format.encoding.bytesPerSample * format.channels
        raw = .allocate(byteCount: rawCapacity, alignment: 16)
    }

    deinit { raw.deallocate() }

    /// Parses the RIFF/WAVE header (PCM 8/16/24/32-bit, IEEE float, WAVE_FORMAT_EXTENSIBLE).
    convenience init(wav bytes: RandomAccessBytes) throws {
        func bad(_ why: String) -> MediaError { MediaError("Could not read the speech audio: \(why)") }
        let header = try bytes.read(offset: 0, count: 12)
        guard header.count == 12, header.prefix(4).elementsEqual("RIFF".utf8),
            header.dropFirst(8).prefix(4).elementsEqual("WAVE".utf8)
        else { throw bad("not a WAV file") }
        var offset = 12
        var format: Format?
        while offset + 8 <= bytes.count {
            let chunk = [UInt8](try bytes.read(offset: offset, count: 8))
            guard chunk.count == 8 else { break }
            let id = String(decoding: chunk[0..<4], as: UTF8.self)
            let size = Int(le32(chunk, 4))
            let body = offset + 8
            if id == "fmt " {
                let fmt = [UInt8](try bytes.read(offset: body, count: min(size, 40)))
                guard fmt.count >= 16 else { throw bad("short fmt chunk") }
                var tag = Int(le16(fmt, 0))
                let channels = Int(le16(fmt, 2))
                let rate = Double(le32(fmt, 4))
                let bits = Int(le16(fmt, 14))
                if tag == 0xFFFE, fmt.count >= 26 { tag = Int(le16(fmt, 24)) }
                let encoding: Encoding? =
                    switch (tag, bits) {
                    case (1, 8): .uint8
                    case (1, 16): .int16
                    case (1, 24): .int24
                    case (1, 32): .int32
                    case (3, 32): .float32
                    case (3, 64): .float64
                    default: nil
                    }
                guard let encoding, channels > 0, rate > 0 else { throw bad("unsupported WAV encoding") }
                format = Format(encoding: encoding, channels: channels, sampleRate: rate)
            } else if id == "data" {
                guard let format else { throw bad("data before fmt") }
                // Streamed WAVs may carry 0 or 0xFFFFFFFF as the size: read to the end of the file.
                let length = (size == 0 || size == 0xFFFF_FFFF) ? bytes.count - body : size
                self.init(bytes: bytes, format: format, dataOffset: body, dataLength: length)
                return
            }
            offset = body + size + (size & 1)
        }
        throw bad("no audio data")
    }

    func nextChunk() throws -> UnsafeBufferPointer<Float>? {
        if cancelled { throw CancellationError() }
        let frameBytes = format.encoding.bytesPerSample * format.channels
        let wanted = min(Self.framesPerChunk * frameBytes, (end - position) / frameBytes * frameBytes)
        guard wanted > 0 else { return nil }
        let data = try bytes.read(offset: position, count: wanted)
        position += data.count
        let frames = data.count / frameBytes
        guard frames > 0 else { return nil }
        let samples = frames * format.channels
        interleaved.reserve(samples)
        let out = interleaved.pointer
        // Copy into aligned storage: a Data slice can start at any byte offset.
        let copied = data.copyBytes(to: UnsafeMutableRawBufferPointer(start: raw, count: rawCapacity))
        precondition(copied == data.count)
        do {
            let raw = UnsafeRawBufferPointer(start: self.raw, count: copied)
            let n = vDSP_Length(samples)
            switch format.encoding {
            case .uint8:
                let p = raw.bindMemory(to: UInt8.self)
                for i in 0..<samples { out[i] = (Float(p[i]) - 128) / 128 }
            case .int16:
                var scale: Float = 1 / 32_768
                vDSP_vflt16(raw.bindMemory(to: Int16.self).baseAddress!, 1, out, 1, n)
                vDSP_vsmul(out, 1, &scale, out, 1, n)
            case .int16BigEndian:
                let p = raw.bindMemory(to: Int16.self)
                for i in 0..<samples { out[i] = Float(Int16(bigEndian: p[i])) / 32_768 }
            case .int24:
                let p = raw.bindMemory(to: UInt8.self)
                for i in 0..<samples {
                    let v = Int32(p[3 * i]) | Int32(p[3 * i + 1]) << 8 | Int32(Int8(bitPattern: p[3 * i + 2])) << 16
                    out[i] = Float(v) / 8_388_608
                }
            case .int32:
                var scale: Float = 1 / 2_147_483_648
                vDSP_vflt32(raw.bindMemory(to: Int32.self).baseAddress!, 1, out, 1, n)
                vDSP_vsmul(out, 1, &scale, out, 1, n)
            case .float32:
                out.update(from: raw.bindMemory(to: Float.self).baseAddress!, count: samples)
            case .float64:
                vDSP_vdpsp(raw.bindMemory(to: Double.self).baseAddress!, 1, out, 1, n)
            }
        }
        if format.channels == 1 { return UnsafeBufferPointer(start: out, count: frames) }
        mono.reserve(frames)
        PCM.downmix(out, channels: format.channels, frames: frames, into: mono.pointer)
        return UnsafeBufferPointer(start: mono.pointer, count: frames)
    }

    func cancel() { cancelled = true }
}

private func le16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
private func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
    UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
}
