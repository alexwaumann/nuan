import AVFoundation
import CoreVideo
import Foundation
import Testing
import TranslateCore
import TranslateMedia
import TranslateStages
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

/// One test's world: a temporary container, a real GRDB file, fake providers behind an in-process
/// server, a pipeline.
struct Harness {
    let env: AppEnvironment
    let reasoning: FakeReasoning
    /// Gemini speech.
    let speech: FakeSpeech
    let elevenLabsSpeech: FakeSpeech
    /// The server (shared with `sibling` processes, as the real one would be).
    let service: LocalNuanService

    var pipeline: Pipeline { env.pipeline }
    var runner: JobRunner { env.runner }
    var db: AppDatabase { env.database }
    var paths: AppPaths { env.paths }

    init(
        reasoning: FakeReasoning = FakeReasoning(),
        speech: FakeSpeech = FakeSpeech(),
        elevenLabsSpeech: FakeSpeech = FakeSpeech(),
        service: LocalNuanService? = nil,
        paths: AppPaths = .temporary(),
        role: ProcessRole = .app,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.reasoning = reasoning
        self.speech = speech
        self.elevenLabsSpeech = elevenLabsSpeech
        let service =
            service
            ?? LocalNuanService(
                reasoning: reasoning, speech: speech, elevenLabsSpeech: elevenLabsSpeech,
                options: StageOptions(maxSpeechCharacters: options?.maxSpeechCharacters ?? 4000), clock: clock)
        self.service = service
        env = try AppEnvironment.fake(
            paths: paths, service: service, role: role, owner: owner, options: options, clock: clock)
    }

    /// Another process on the same container and database file, talking to the same server.
    func sibling(
        owner: String,
        options: PipelineOptions? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> Harness {
        try Harness(
            reasoning: reasoning, speech: speech, elevenLabsSpeech: elevenLabsSpeech, service: service, paths: paths, owner: owner,
            options: options, clock: clock)
    }

    /// The same process after a restart against a server that lost its jobs (or another server).
    func freshServerSibling(
        reasoning: FakeReasoning = FakeReasoning(),
        speech: FakeSpeech = FakeSpeech(),
        owner: String,
        options: PipelineOptions? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> Harness {
        try Harness(reasoning: reasoning, speech: speech, paths: paths, owner: owner, options: options, clock: clock)
    }

    @discardableResult
    func create(_ input: CreateMessageInput, file: URL? = nil) async throws -> Message {
        try await pipeline.createMessage(input, file: file)
    }

    func settled(_ id: String) async throws -> Message {
        await runner.settle(id)
        return try #require(try db.messages.get(id))
    }

    func row(_ id: String) throws -> MessageRow {
        try #require(try db.messages.row(id))
    }

    func settings(_ change: (inout Settings) -> Void) throws {
        try db.settings.update(change)
    }

    func contact(
        name: String = "Mew", origin: String = "", register: Register = .casual, wantAudio: Bool = true
    ) throws -> Contact {
        try db.contacts.create(
            ContactInput(
                name: name, lang: "th", gender: .female, relativeAge: .younger, relationship: "friend", origin: origin,
                defaultRegister: register, defaultWantAudio: wantAudio, notes: ""))
    }

    /// A copy of `source` in Inbox (what the share extension does).
    func inbox(copying source: URL) throws -> URL {
        let dest = paths.newInboxURL(ext: source.pathExtension)
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }

    func inbox(data: Data, ext: String) throws -> URL {
        let dest = paths.newInboxURL(ext: ext)
        try data.write(to: dest)
        return dest
    }

    func files(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    /// Every file under Media/, relative.
    func mediaFiles() -> [String] {
        [paths.mediaSource, paths.mediaAudio, paths.mediaCards].flatMap { dir in
            files(in: dir).map { "\(dir.lastPathComponent)/\($0.lastPathComponent)" }
        }.sorted()
    }

    /// A message row inserted directly (no job), with an expired lease from a dead process.
    func insertAbandoned(_ new: NewMessage, status: MessageStatus, resumeCount: Int = 0) throws -> String {
        let m = try db.messages.create(new)
        _ = try db.messages.update(m.id) {
            $0.status = status
            $0.resumeCount = resumeCount
        }
        _ = try db.messages.claim(m.id, owner: "ext:dead", now: Date().addingTimeInterval(-120))
        return m.id
    }
}

struct TimedOut: Error {}

/// A settable clock.
final class TestClock: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var value = Date()

    var now: Date { lock.withLock { value } }
    func advance(by seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

/// Polls `condition` until it holds.
func waitUntil(
    timeout: Duration = .seconds(20), sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting", sourceLocation: sourceLocation)
    throw TimedOut()
}

func expectPipelineError(
    _ kind: PipelineError.Kind, _ message: String, sourceLocation: SourceLocation = #_sourceLocation,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        Issue.record("expected \(kind): \(message)", sourceLocation: sourceLocation)
    } catch let e as PipelineError {
        #expect(e.kind == kind, sourceLocation: sourceLocation)
        #expect(e.message == message, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

func thrownMessage(_ body: () async throws -> Void) async -> String? {
    do {
        try await body()
        return nil
    } catch {
        return userMessage(error)
    }
}

// MARK: - Generated media

enum TestMedia {
    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "PipelineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    enum MovieAudio { case none, tone, silent }

    /// A short "screen recording": H.264 160x120 at 10 fps plus stereo 44.1 kHz AAC (tone or
    /// digital silence).
    static func movie(seconds: Double = 1, audio: MovieAudio) async throws -> URL {
        let url = try tempDir().appending(path: "rec.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 120,
            ])
        writer.add(video)

        let sampleRate = 44_100.0
        let format = try pcmFormat(sampleRate: sampleRate, channels: 2)
        var audioInput: AVAssetWriterInput?
        if audio != .none {
            var stereo = AudioChannelLayout()
            stereo.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: sampleRate,
                    AVEncoderBitRateKey: 128_000,
                    AVChannelLayoutKey: Data(bytes: &stereo, count: MemoryLayout<AudioChannelLayout>.size),
                ],
                sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let fps = 10
        let frames = Int(seconds * Double(fps))
        let audioFrames = Int(seconds * sampleRate)
        var written = 0
        for i in 0..<frames {
            while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.featureUnsupported) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.featureUnsupported) }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(i * 20 % 255), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            _ = adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps)))

            if let audioInput {
                let until = min(audioFrames, Int(Double(i + 1) / Double(fps) * sampleRate))
                while written < until {
                    let n = min(4_096, until - written)
                    var samples = [Float](repeating: 0, count: n * 2)
                    if audio == .tone {
                        for f in 0..<n {
                            let v = Float(0.5 * sin(2 * Double.pi * 440 * Double(written + f) / sampleRate))
                            samples[2 * f] = v
                            samples[2 * f + 1] = v
                        }
                    }
                    let sb = try sampleBuffer(samples, frames: n, format: format, offset: written, rate: sampleRate)
                    while !audioInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                    _ = audioInput.append(sb)
                    written += n
                }
            }
        }
        video.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    static func pcmFormat(sampleRate: Double, channels: Int) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else { throw CocoaError(.featureUnsupported) }
        return format
    }

    static func sampleBuffer(_ samples: [Float], frames: Int, format: CMAudioFormatDescription, offset: Int, rate: Double)
        throws -> CMSampleBuffer
    {
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw CocoaError(.featureUnsupported) }
        samples.withUnsafeBytes {
            _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: Int64(offset), timescale: CMTimeScale(rate)), packetDescriptions: nil,
            sampleBufferOut: &sb)
        guard let sb else { throw CocoaError(.featureUnsupported) }
        return sb
    }

    /// An Ogg stream whose codec AVFoundation does not know (takes the passthrough route), padded
    /// with `padding` extra bytes.
    static func unknownOgg(padding: Int = 0) -> Data {
        var sequence: UInt32 = 0
        var data = oggPage(packets: [Data("XyzzyHead-unknown-codec".utf8)], granule: 0, sequence: &sequence, flags: 0x02)
        data.append(oggPage(packets: [Data(repeating: 0x5A, count: 400)], granule: 48_000, sequence: &sequence, flags: 0x04))
        if padding > 0 { data.append(Data(repeating: 0x5A, count: padding)) }
        return data
    }

    static func oggPage(packets: [Data], granule: UInt64, sequence: inout UInt32, flags: UInt8) -> Data {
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
        var page = Data("OggS".utf8)
        page.append(0)
        page.append(flags)
        withUnsafeBytes(of: granule.littleEndian) { page.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(0x5452_414E).littleEndian) { page.append(contentsOf: $0) }
        withUnsafeBytes(of: sequence.littleEndian) { page.append(contentsOf: $0) }
        page.append(contentsOf: [0, 0, 0, 0])
        page.append(UInt8(lacing.count))
        page.append(contentsOf: lacing)
        page.append(body)
        var crc: UInt32 = 0
        for byte in page { crc = (crc << 8) ^ crcTable[Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)] }
        withUnsafeBytes(of: crc.littleEndian) { page.replaceSubrange(22..<26, with: $0) }
        sequence += 1
        return page
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = (r & 0x8000_0000) != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }
}
