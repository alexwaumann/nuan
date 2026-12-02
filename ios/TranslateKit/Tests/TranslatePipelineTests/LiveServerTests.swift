import Foundation
import Testing
import TranslateCore
import TranslateMedia
import TranslateServerClient
import TranslateStore
import TranslateTestSupport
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

    /// Two live turns through the app's LiveSession and client: an English one made with macOS
    /// `say` (the owner) and the Thai fixture (the other person). Prints what came back and how
    /// long each turn took. Speech is tried only when the server offers ElevenLabs voices.
    @MainActor
    @Test(.timeLimit(.minutes(3)))
    func liveTurnsInBothDirections() async throws {
        let env = try AppEnvironment.hosted(
            paths: .temporary(), darwinName: nil, serverURL: Self.serverURL, identity: InMemoryDeviceIdentityStore(), role: .app)
        let english = env.paths.tmp.appending(path: "owner-turn.m4a")
        try FileManager.default.createDirectory(at: env.paths.tmp, withIntermediateDirectories: true)
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = [
            "-o", english.path, "--file-format=m4af", "--data-format=aac",
            "Shall we go for dinner at seven tonight? I booked a table at the place by the river for the two of us.",
        ]
        try say.run()
        say.waitUntilExit()
        let audio = FileFeederAudio(files: [english, Fixtures.media("thai-sample.wav")])
        let catalog = try? await env.service.voices()
        let voices = LiveVoices.defaults(catalog: catalog, ownerGender: .male, otherGender: .female)
        let session = LiveSession(
            setup: .init(
                owner: OwnerProfile(lang: "en", gender: .male), contactId: nil,
                person: LivePerson(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend"),
                register: .casual, ownerWordsVoice: voices.ownerWords?.choice, otherWordsVoice: voices.otherWords?.choice),
            live: env.live, audio: audio, store: env.liveStore,
            preferences: LivePreferences(speakToOther: voices.ownerWords != nil, speakToOwner: false))

        for side in [LiveSpeaker.owner, .other] {
            let start = ContinuousClock.now
            session.press(side)
            await session.release(side)
            let took = ContinuousClock.now - start
            #expect(session.notice == nil, "\(String(describing: session.notice))")
            let last = try #require(session.last)
            print("live turn (\(side.rawValue), \(took)): heard \"\(last.transcript)\" -> \"\(last.translation)\"")
            #expect(last.speaker == side && !last.transcript.isEmpty && !last.translation.isEmpty)
            #expect(last.sourceLang == (side == .owner ? "en" : "th"))
            if side == .owner, voices.ownerWords != nil {
                await session.waitForSpeech()
                print("live speech: \(audio.played.map(\.count)) bytes, error: \(session.speechError ?? "-")")
            }
        }
        let turns = try env.database.live.turns(session.conversationId)
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { $0.audioMediaId != nil })
    }
}

/// Hands the session prerecorded files instead of the microphone, and collects what it would play.
@MainActor
final class FileFeederAudio: LiveAudioIO {
    var level: Float = 0
    var onInterruption: (@MainActor () -> Void)?
    private var files: [URL]
    private var current: URL?
    private(set) var played: [Data] = []

    init(files: [URL]) { self.files = files }

    func activate() throws {}
    func deactivate() {}
    func startRecording() throws {
        let source = files.removeFirst()
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(source.pathExtension)")
        try FileManager.default.copyItem(at: source, to: copy)
        current = copy
    }
    func stopRecording() async -> LiveRecording? {
        defer { current = nil }
        return current.map { LiveRecording(url: $0, seconds: 3) }
    }
    func cancelRecording() { current = nil }
    func play(_ stream: SpeechStream) async throws -> Data {
        var all = Data()
        for try await chunk in stream.chunks { all.append(chunk) }
        played.append(all)
        return all
    }
    func stopPlayback() {}
}
