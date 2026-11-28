import Foundation
import Testing
import TranslateCore
import TranslateElevenLabs

/// Path of a file holding an ElevenLabs key (never the key itself, so it stays out of logs and
/// build settings). For xcodebuild, export `TEST_RUNNER_BETWEEN_LIVE_ELEVENLABS_KEY_FILE`.
private let liveKeyFile: String? = {
    let env = ProcessInfo.processInfo.environment
    return (env["BETWEEN_LIVE_ELEVENLABS_KEY_FILE"] ?? env["TEST_RUNNER_BETWEEN_LIVE_ELEVENLABS_KEY_FILE"])
        .flatMap { $0.isEmpty ? nil : $0 }
}()

/// Opt-in check against the real API: the key check, the voice list, then one short Thai and one
/// short English line with a premade voice (about 60 credits). Optional:
/// `BETWEEN_LIVE_ELEVENLABS_OUT_DIR` keeps the two WAV files there.
@Suite(.enabled(if: liveKeyFile != nil, "set BETWEEN_LIVE_ELEVENLABS_KEY_FILE to run"), .serialized)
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
        let outDir = ProcessInfo.processInfo.environment["BETWEEN_LIVE_ELEVENLABS_OUT_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_BETWEEN_LIVE_ELEVENLABS_OUT_DIR"]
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
