import Foundation
import Testing
import TranslateCore
import TranslateElevenLabs

/// Path of a file holding an ElevenLabs key (never the key itself, so it stays out of logs and
/// build settings). For xcodebuild, export `TEST_RUNNER_NUAN_LIVE_ELEVENLABS_KEY_FILE`.
private let liveKeyFile: String? = {
    let env = ProcessInfo.processInfo.environment
    return (env["NUAN_LIVE_ELEVENLABS_KEY_FILE"] ?? env["TEST_RUNNER_NUAN_LIVE_ELEVENLABS_KEY_FILE"])
        .flatMap { $0.isEmpty ? nil : $0 }
}()

/// The key itself, for the live-conversation check (`NUAN_LIVE_ELEVENLABS_KEY`), or read from
/// `NUAN_LIVE_ELEVENLABS_KEY_FILE`.
private let liveKey: String? = {
    let env = ProcessInfo.processInfo.environment
    if let k = (env["NUAN_LIVE_ELEVENLABS_KEY"] ?? env["TEST_RUNNER_NUAN_LIVE_ELEVENLABS_KEY"])?
        .trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty
    {
        return k
    }
    guard let file = liveKeyFile, let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
    let k = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return k.isEmpty ? nil : k
}()

/// Opt-in check against the real API: the key check, the voice list, then one short Thai and one
/// short English line with a premade voice (about 60 credits). Optional:
/// `NUAN_LIVE_ELEVENLABS_OUT_DIR` keeps the two WAV files there.
@Suite(.enabled(if: liveKeyFile != nil, "set NUAN_LIVE_ELEVENLABS_KEY_FILE to run"), .serialized)
struct LiveSmokeTests {
    static let roger = "CwhRBWXzGAHq8TQ4Fs17"

    func key() throws -> String {
        let path = try #require(liveKeyFile)
        let k = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(!k.isEmpty)
        return k
    }

    @Test func liveCheckVoicesAndSpeech() async throws {
        let key = try key()
        let client = ElevenLabsClient(apiKey: { key })

        let check = await ElevenLabsAccount(client: client).check(key: key)
        #expect(check.canSave, "key check: \(check)")
        let before = try await ElevenLabsAccount(client: client).subscription()
        let after = try await ElevenLabsAccount(client: client).subscription()
        #expect(after.used == before.used, "the check spends no credits")

        let voices = try await ElevenLabsVoices(client: client).list()
        #expect(voices.contains { $0.id == Self.roger })

        let speech = ElevenLabsSpeech(client: client)
        let lines: [(lang: String, text: String, tone: ToneID)] = [
            ("th", "วันนี้เป็นยังไงบ้าง <laugh> คิดถึงนะ", .warm),
            ("en", "Hey, how was your day? <short pause> I'll call you tonight.", .playful),
        ]
        let outDir = ProcessInfo.processInfo.environment["NUAN_LIVE_ELEVENLABS_OUT_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_NUAN_LIVE_ELEVENLABS_OUT_DIR"]
        for line in lines {
            let wav = try await speech.synthesize(
                SpeechRequest(text: line.text, style: "", voice: Self.roger, lang: line.lang, tone: line.tone, register: .casual))
            #expect(wav.starts(with: Data("RIFF".utf8)))
            #expect(wav.subdata(in: 8..<12) == Data("WAVE".utf8))
            #expect(wav.count > 24_000, "at least half a second of 24 kHz 16-bit audio")
            if let outDir, !outDir.isEmpty {
                try wav.write(to: URL(fileURLWithPath: outDir).appending(path: "smoke-\(line.lang).wav"))
            }
        }
    }
}

/// Opt-in check of live-conversation speech against the real API: `eleven_v4_turbo` streamed as
/// raw PCM, one Thai and one English line with a premade voice (about 150 characters), with the
/// generation deleted from the history afterwards. Prints how long the first audio and the whole
/// line took. Set `NUAN_LIVE_ELEVENLABS_KEY` (or `NUAN_LIVE_ELEVENLABS_KEY_FILE`); the key needs
/// the text to speech and speech_history_write permissions. Optional:
/// `NUAN_LIVE_ELEVENLABS_OUT_DIR` keeps the audio there as WAV files.
@Suite(.enabled(if: liveKey != nil, "set NUAN_LIVE_ELEVENLABS_KEY to run"), .serialized)
struct LiveStreamingSmokeTests {
    @Test func liveTurboSpeechStreams() async throws {
        let key = try #require(liveKey)
        let client = ElevenLabsClient(apiKey: { key })
        let cleanups = CleanupLog()
        let speech = ElevenLabsStreamingSpeech(
            client: client, model: { "eleven_v4_turbo" }, history: .deleteAfterSynthesis, onHistoryCleanup: { cleanups.add($0) })
        let outDir = ProcessInfo.processInfo.environment["NUAN_LIVE_ELEVENLABS_OUT_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_NUAN_LIVE_ELEVENLABS_OUT_DIR"]
        let lines: [(lang: String, text: String)] = [
            ("th", "เย็นนี้ไปกินข้าวกันนะ เราจองโต๊ะไว้ทุ่มครึ่ง ที่ร้านเดิมริมแม่น้ำ"),
            ("en", "Let's have dinner tonight. I booked a table for seven thirty at our usual place by the river."),
        ]
        let recorder = UsageRecorder()
        for line in lines {
            let start = ContinuousClock.now
            let stream = try await ProviderUsage.$recorder.withValue(recorder) {
                try await speech.stream(SpeechRequest(text: line.text, style: "", voice: LiveSmokeTests.roger, lang: line.lang, register: .casual))
            }
            #expect(stream.sampleRate == 24_000)
            var pcm = Data()
            var first: Duration?
            for try await chunk in stream.chunks {
                if first == nil { first = ContinuousClock.now - start }
                #expect(chunk.count % 2 == 0)
                pcm.append(chunk)
            }
            let total = ContinuousClock.now - start
            let seconds = Double(pcm.count) / 48_000
            print("live speech \(line.lang): first audio after \(first ?? .zero), complete after \(total), \(seconds) s of audio")
            #expect(seconds > 1.5, "a sentence of audio")
            if let outDir, !outDir.isEmpty {
                try wavFile(pcm).write(to: URL(fileURLWithPath: outDir).appending(path: "live-\(line.lang).wav"))
            }
        }
        // Usage was recorded once per line, priced by characters.
        #expect(recorder.calls.count == 2)
        #expect(recorder.calls.allSatisfy { $0.model == "eleven_v4_turbo" && $0.outcome == .success && ($0.characters ?? 0) > 0 })
        // History clean-up runs after each line. A delete that finds the item not saved yet is
        // tried again for a few seconds, so wait for both outcomes.
        for _ in 0..<150 where cleanups.all.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        print("history clean-up: \(cleanups.all)")
        #expect(cleanups.all.count == 2)
        #expect(cleanups.all.allSatisfy { $0 == .deleted }, "history items deleted (needs speech_history_write)")
    }

    func wavFile(_ pcm: Data) -> Data {
        var out = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count)
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(24_000); u32(48_000); u16(2); u16(16)
        out.append(contentsOf: Array("data".utf8)); u32(pcm.count)
        out.append(pcm)
        return out
    }
}

final class CleanupLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ElevenLabsSpeech.HistoryCleanup] = []
    func add(_ c: ElevenLabsSpeech.HistoryCleanup) { lock.withLock { items.append(c) } }
    var all: [ElevenLabsSpeech.HistoryCleanup] { lock.withLock { items } }
}
