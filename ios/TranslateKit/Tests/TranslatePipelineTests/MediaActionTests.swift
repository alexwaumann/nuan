import Foundation
import Testing
import TranslateCore
import TranslateMedia
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

@Suite("Media routes and media actions")
struct MediaActionTests {
    @Test func passthroughOggSkipsTheSilenceCheckAndSendsTheOriginalBytes() async throws {
        let h = try Harness()
        let bytes = TestMedia.unknownOgg()
        let file = try h.inbox(data: bytes, ext: "ogg")
        let created = try await h.create(CreateMessageInput(direction: .understand), file: file)
        #expect(created.inputKind == .audio)
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        let audioId = try #require(m.audioMediaId)
        #expect(h.mediaFiles() == ["source/\(audioId).ogg"])
        #expect(h.files(in: h.paths.inbox).isEmpty)
        let call = try #require(h.reasoning.calls("understand").first)
        let audio = try #require(call.audio)
        #expect(audio.mimeType == "audio/ogg")
        #expect(try Data(contentsOf: audio.fileURL) == bytes)
        #expect(call.prompt.contains("The message is the attached audio"))
    }

    @Test func requestTooLargeIsRefusedBeforeAnyProviderCall() async throws {
        let h = try Harness()
        let file = try h.inbox(data: TestMedia.unknownOgg(padding: 16 * 1024 * 1024), ext: "ogg")
        let created = try await h.create(CreateMessageInput(direction: .reply), file: file)
        let m = try await h.settled(created.id)
        #expect(m.status == .failed)
        #expect(m.error == "Request too large for the model (over 20 MB). Try a shorter recording.")
        #expect(h.reasoning.calls.isEmpty)
        #expect(h.speech.callCount == 0)
        #expect(h.files(in: h.paths.inbox).isEmpty)
    }

    @Test func unreadableFileIsRefusedAtCreation() async throws {
        let h = try Harness()
        let file = try h.inbox(data: Data(repeating: 7, count: 2048), ext: "bin")
        let message = await thrownMessage { try await h.create(CreateMessageInput(direction: .understand), file: file) }
        #expect(message == MediaMessages.unreadable)
        #expect(h.files(in: h.paths.inbox).isEmpty)
    }

    @Test func aFileOutsideTheContainerIsCopiedIntoInbox() async throws {
        let h = try Harness()
        let outside = try TestMedia.tempDir().appending(path: "voice.m4a")
        try FileManager.default.copyItem(at: Fixtures.media("source.m4a"), to: outside)
        let created = try await h.create(CreateMessageInput(direction: .understand), file: outside)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(try await h.settled(created.id).status == .ready)
        #expect(h.files(in: h.paths.inbox).isEmpty)
    }

    @Test func voiceSamplesAreCachedAndConcurrentRequestsShareOneCall() async throws {
        let h = try Harness(speech: FakeSpeech(delay: .milliseconds(200)))
        async let a = h.pipeline.voiceSample(voice: "Kore", lang: "th")
        async let b = h.pipeline.voiceSample(voice: "Kore", lang: "th-TH")
        let (first, second) = try await (a, b)
        #expect(first == second)
        #expect(first.lastPathComponent == "Kore-th.m4a")
        #expect(first.deletingLastPathComponent().standardizedFileURL == h.paths.voiceSamples.standardizedFileURL)
        #expect(Pipeline.isNonEmptyFile(first))
        #expect(h.speech.callCount == 1)
        let call = try #require(h.speech.calls.first)
        #expect(call.style == "natural, relaxed, conversational")
        #expect(call.voice == "Kore")
        #expect(call.lang == "th")
        #expect(call.text == (try Languages.require("th")).voiceSampleText)

        _ = try await h.pipeline.voiceSample(voice: "Kore", lang: "th")
        #expect(h.speech.callCount == 1)
        _ = try await h.pipeline.voiceSample(voice: "Kore", lang: "en")
        #expect(h.speech.callCount == 2)
        #expect(h.files(in: h.paths.tmp).isEmpty)

        await expectPipelineError(.notFound, "Unknown voice.") { _ = try await h.pipeline.voiceSample(voice: "Nope", lang: "th") }
    }

    @Test func aFailedVoiceSampleIsNotCached() async throws {
        let h = try Harness(speech: FakeSpeech(failure: ProviderError("tts down")))
        #expect(await thrownMessage { _ = try await h.pipeline.voiceSample(voice: "Kore", lang: "th") } == "tts down")
        h.speech.failure = nil
        _ = try await h.pipeline.voiceSample(voice: "Kore", lang: "th")
        #expect(h.speech.callCount == 2)
    }

    @Test func missingCardIsRebuiltFromTheAudioUnderTheSameId() async throws {
        let h = try Harness()
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun")).id)
        let render = try #require(m.renders.first)
        let cardId = try #require(render.videoCardMediaId)
        let card = try #require(try h.env.media.resolve(cardId))
        let present = try await h.pipeline.rebuildCardIfMissing(render)
        #expect(present?.url == card.url)

        try FileManager.default.removeItem(at: card.url)  // not restored from backup
        #expect(try h.env.media.resolve(cardId) == nil)
        let rebuilt = try #require(try await h.pipeline.rebuildCardIfMissing(render))
        #expect(rebuilt.id == cardId)
        #expect(rebuilt.kind == .renderCard)
        #expect(rebuilt.mime == "video/mp4")
        #expect(rebuilt.size > 0)
        #expect(try h.env.media.resolve(cardId) != nil)
        #expect(h.files(in: h.paths.tmp).isEmpty)

        // No audio: nothing to rebuild.
        var silent = render
        silent.audioMediaId = nil
        silent.videoCardMediaId = nil
        #expect(try await h.pipeline.rebuildCardIfMissing(silent) == nil)
    }

    @Test func retentionSweepRunsAtMostHourlyUnlessForced() async throws {
        let clock = TestClock()
        let h = try Harness(clock: { clock.now })
        try h.settings { $0.retentionDays = 1 }
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun")).id)
        #expect(h.mediaFiles().count == 2)
        #expect(try await h.pipeline.runRetentionSweep() == 0)
        #expect(try await h.pipeline.runRetentionSweep() == nil)
        clock.advance(by: 1800)
        #expect(try await h.pipeline.runRetentionSweep() == nil)
        #expect(try await h.pipeline.runRetentionSweep(force: true) == 0)
        clock.advance(by: 3 * 86_400)
        #expect(try await h.pipeline.runRetentionSweep() == 2)
        #expect(h.mediaFiles().isEmpty)
        // Text stays.
        #expect(try h.db.messages.get(m.id)?.renders.first?.text == "วันนี้สนุกมากเลย 555")
    }
}
