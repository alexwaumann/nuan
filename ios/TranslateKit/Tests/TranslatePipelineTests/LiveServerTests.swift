import Foundation
import Testing
import TranslateCore
import TranslateStore
@testable import TranslatePipeline

/// Opt-in: the real client and pipeline against a running Nuan server (which calls the real
/// providers and spends money). Set `NUAN_LIVE_SERVER_URL`, for example http://127.0.0.1:8080
/// (for xcodebuild, `TEST_RUNNER_NUAN_LIVE_SERVER_URL`).
@Suite("Live server", .enabled(if: ProcessInfo.processInfo.environment["NUAN_LIVE_SERVER_URL"] != nil))
struct LiveServerTests {
    static var serverURL: URL {
        URL(string: ProcessInfo.processInfo.environment["NUAN_LIVE_SERVER_URL"] ?? "") ?? ServerConfiguration.defaultURL
    }

    @Test(.timeLimit(.minutes(3)))
    func aVoiceNoteIsUnderstoodAndAReplyIsWrittenAndSpoken() async throws {
        let identity = InMemoryDeviceIdentityStore()
        let env = try AppEnvironment.hosted(
            paths: .temporary(), darwinName: nil, serverURL: Self.serverURL, identity: identity, role: .app)

        let deviceId = try await env.service.deviceId()
        let status = try await env.service.status()
        print("live: device \(deviceId), plan \(status.plan)")
        let catalog = try await env.service.voices()
        #expect(catalog.voices.contains { $0.provider == .gemini })

        // Understand: someone else's Thai text.
        let heard = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ วันนี้กินข้าวยัง"))
        await env.runner.settle(heard.id)
        let understood = try #require(try env.database.messages.get(heard.id))
        #expect(understood.status == .ready, "\(understood.error ?? "")")
        let intent = try #require(understood.intent)
        print("live: understand gist: \(intent.gist)")
        #expect(!intent.gist.isEmpty)
        #expect(try env.database.messages.row(heard.id)?.understandJobId == nil)

        // Reply with speech: understand, then render with the default Gemini voice.
        let reply = try await env.pipeline.createMessage(
            CreateMessageInput(direction: .reply, text: "I miss you too. I already ate, did you?", wantAudio: true))
        await env.runner.settle(reply.id)
        let written = try #require(try env.database.messages.get(reply.id))
        #expect(written.status == .ready, "\(written.error ?? "")")
        let render = try #require(written.renders.first, "\(written.error ?? "no render")")
        print("live: render text: \(render.text) / back: \(render.backTranslation) / voice: \(render.audioVoice ?? "-") / audioError: \(render.audioError ?? "-")")
        #expect(!render.text.isEmpty)
        #expect(render.audioMediaId != nil, "\(render.audioError ?? "")")
        #expect(render.videoCardMediaId != nil)
        if let audio = render.audioMediaId, let file = try env.media.resolve(audio) {
            let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print("live: m4a \(size) bytes")
            #expect(size > 1000)
        }
        let row = try #require(try env.database.messages.row(reply.id))
        #expect(row.understandJobId == nil)
        #expect(row.renderJobId == nil)

        let after = try await env.service.status()
        if let allowance = after.allowance {
            print("live: spent \(allowance.spentUSD) of \(allowance.limitUSD)")
        }
    }
}
