import Fluent
import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

/// Opt-in: calls the real Gemini API through the whole HTTP flow (register, session, understand,
/// render with speech, decrypt, acknowledge). Set NUAN_LIVE_GEMINI_KEY to run it. Set
/// NUAN_LIVE_DATA_DIR to keep the database there (then `nuan-server usage` can read it).
@Suite struct LiveSmokeTests {
    static var key: String? { ProcessInfo.processInfo.environment["NUAN_LIVE_GEMINI_KEY"].flatMap { $0.isEmpty ? nil : $0 } }

    @Test(.enabled(if: key != nil), .timeLimit(.minutes(5)))
    func understandAndRenderAgainstGemini() async throws {
        LogStore.bootstrap
        let dataDir = ProcessInfo.processInfo.environment["NUAN_LIVE_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appending(path: "nuan-live-\(UUID().uuidString)")
        let config = ServerConfig()
        let app = try await Application.make(.testing)
        let key = Self.key
        let providers = makeProviders(config, log: SafeLog(app.logger), geminiKey: { key }, elevenLabsKey: { nil })
        try await configure(
            app,
            ServerSetup(
                config: config, catalog: .builtIn, database: .sqliteFile(dataDir.appending(path: "nuan.sqlite").path),
                dataDirectory: dataDir, providers: providers))
        try await app.asyncBoot()
        let s = TestServer.adopt(app, method: .running(port: 0))
        do {
            let d = try await s.signIn()

            let understand = Samples.understand(text: "คิดถึงมากเลยนะ วันนี้กินข้าวยัง")
            let u = try await s.run(d, understand)
            #expect(u.status == .succeeded, "errorCode: \(u.errorCode ?? "-")")
            let intent = try #require(try d.open(u).intent)
            #expect(!intent.gist.isEmpty)

            let render = CreateJobRequest(
                id: UUID().uuidString, kind: .render,
                render: RenderJobInput(
                    direction: .reply, owner: Samples.owner, targetLang: "th",
                    intent: Self.replyIntent, contact: Samples.contact, tone: .auto, register: .casual,
                    speech: VoiceChoice(provider: .gemini, voiceId: "Kore")))
            let r = try await s.run(d, render)
            #expect(r.status == .succeeded, "errorCode: \(r.errorCode ?? "-")")
            let result = try d.open(r)
            #expect(result.render?.text.isEmpty == false)
            #expect(result.audio?.data.prefix(4) == Data("RIFF".utf8), "audioError: \(result.render?.audioError ?? "-")")
            #expect(try await s.send(.POST, "/v1/jobs/\(r.id)/ack", headers: d.headers).status == .noContent)

            let calls = try await UsageCallRecord.query(on: app.db).all()
            #expect(calls.allSatisfy { $0.priced })
            #expect(calls.contains { $0.stage == "understand" && $0.inputTextTokens > 0 && $0.outputTextTokens > 0 })
            #expect(calls.contains { $0.stage == "speech" && $0.outputAudioTokens > 0 })
            for c in calls.sorted(by: { $0.createdAt < $1.createdAt }) {
                // Counts only: printed so the smoke run shows tokens, time and cost per call.
                print(
                    "live usage: \(c.stage) model=\(c.model) thinking=\(c.thinkingLevel ?? "default") in=\(c.inputTextTokens)+\(c.inputAudioTokens)a out=\(c.outputTextTokens)+\(c.outputAudioTokens)a thought=\(c.thoughtTokens) total=\(c.totalTokens) ms=\(c.milliseconds) attempts=\(c.attempts) cost=\(String(format: "%.6f", c.costUSD))"
                )
            }
            await app.nuan.runner.drain()
            try await app.asyncShutdown()
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
    }

    /// What the owner wants to say ("I miss you too, see you tomorrow").
    static let replyIntent = Intent(
        sourceLang: "en", transcript: "I miss you too, see you tomorrow!", tokens: [],
        gist: "They miss the contact too and look forward to tomorrow.",
        speechActs: [
            SpeechAct(type: .expressFeeling, content: "misses them too", needsReply: false),
            SpeechAct(type: .inform, content: "will see them tomorrow", needsReply: false),
        ],
        emotion: Intent.Emotion(primary: "affection", intensity: 2, evidence: "too, exclamation"),
        stance: Intent.Stance(register: .casual, directness: .direct, sincerity: .literal), implied: [], culturalNotes: [],
        mustPreserve: ["tomorrow"], ambiguities: [], literalTranslation: "I miss you too, see you tomorrow!",
        speakerGender: .male, suggestedTone: .warm, confidence: 0.95)
}

