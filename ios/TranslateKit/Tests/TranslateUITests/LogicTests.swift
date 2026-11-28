import Foundation
import SwiftUI
import Testing
import TranslateCore
import TranslateTestSupport
@testable import TranslateUI

@Suite("Wording")
struct WordingTests {
    @Test func actLabelsDependOnWhose() {
        #expect(IntentWording.actLabel(.inform, .theirs) == "Telling you")
        #expect(IntentWording.actLabel(.inform, .mine) == "Telling them")
        #expect(IntentWording.actLabel(.request, .theirs) == "Asking you to")
        #expect(IntentWording.actLabel(.request, .mine) == "Asking them to")
        #expect(IntentWording.actLabel(.expressFeeling, .mine) == "Sharing a feeling")
        #expect(IntentWording.actLabel(.refuse, .theirs) == "Declining")
        // Every kind has a label in both perspectives.
        for kind in SpeechAct.Kind.allCases {
            #expect(!IntentWording.actLabel(kind, .theirs).isEmpty)
            #expect(!IntentWording.actLabel(kind, .mine).isEmpty)
        }
    }

    @Test func intensityAndConfidence() {
        #expect(IntentWording.intensityWord(1) == "a little")
        #expect(IntentWording.intensityWord(2) == "clearly")
        #expect(IntentWording.intensityWord(3) == "strongly")
        #expect(IntentWording.intensityWord(0) == "")
        #expect(IntentWording.intensityWord(4) == "")
        #expect(IntentWording.confidenceText(0.86) == "86% sure")
        #expect(IntentWording.confidenceText(0.125) == "13% sure")  // Math.round rounds .5 up
        #expect(IntentWording.confidenceText(1) == "100% sure")
        #expect(IntentWording.isLowConfidence(0.59))
        #expect(!IntentWording.isLowConfidence(0.6))
        #expect(IntentWording.lowConfidenceWarning(hasAmbiguities: true).contains("“Could also mean”"))
        #expect(IntentWording.lowConfidenceWarning(hasAmbiguities: false) == "This reading is uncertain. Re-read with the stronger model to double-check.")
    }

    @Test func transcriptIsHiddenForOwnTypedText() {
        let i = PreviewData.replyIntent
        #expect(!IntentWording.showsTranscript(i, inputKind: .text, whose: .mine))
        #expect(IntentWording.showsTranscript(i, inputKind: .audio, whose: .mine))
        #expect(IntentWording.showsTranscript(i, inputKind: .text, whose: .theirs))
        var empty = i
        empty.transcript = ""
        #expect(!IntentWording.showsTranscript(empty, inputKind: .audio, whose: .theirs))
    }

    @Test func chips() {
        #expect(IntentWording.speakerChip(.female, whose: .theirs) == "Female speaker")
        #expect(IntentWording.speakerChip(.neutral, whose: .theirs) == nil)
        #expect(IntentWording.speakerChip(.male, whose: .mine) == nil)
        #expect(IntentWording.stanceChip("softened") == "Softened")
        #expect(IntentWording.sincerityIsWarning(.sarcastic))
        #expect(IntentWording.sincerityIsWarning(.unclear))
        #expect(!IntentWording.sincerityIsWarning(.playful))
        #expect("tired but affectionate".capitalizedWords == "Tired But Affectionate")
        #expect(IntentWording.intensityDots(3) == "●●●")
    }

    @Test func perspectiveFromDirection() {
        #expect(IntentPerspective(direction: .reply) == .mine)
        #expect(IntentPerspective(direction: .understand) == .theirs)
        #expect(IntentWording.cardTitle(.theirs) == "What they mean")
        #expect(IntentWording.cardAccessibilityLabel(.theirs) == "What they meant")
        #expect(IntentWording.editorTitle(.mine) == "Edit what you mean")
        #expect(IntentWording.editorTitle(.theirs) == "Correct the reading")
    }

    @Test func renderWording() {
        #expect(RenderWording.toneSummary(PreviewData.replyRender) == "Auto · Affectionate")
        #expect(RenderWording.toneSummary(PreviewData.plainRender) == "Sincere")
        var noFlag = PreviewData.plainRender
        noFlag.toneAuto = nil
        #expect(RenderWording.toneSummary(noFlag) == "Sincere")
        #expect(RenderWording.backTranslationTitle(targetLang: "th") == "How it reads (back from Thai)")
        #expect(RenderWording.backTranslationTitle(targetLang: "th-TH") == "How it reads (back from Thai)")
        #expect(RenderWording.backTranslationTitle(targetLang: "xx") == "How it reads")
        #expect(RenderWording.audioError("busy") == "Audio couldn't be made: busy")
        #expect(RenderWording.showsAudioSection(PreviewData.replyRender))
        #expect(!RenderWording.showsAudioSection(PreviewData.plainRender))
        #expect(RenderWording.showsAudioSection(PreviewData.audioFailedRender))
        #expect(RenderWording.accessibilityLabel(PreviewData.plainRender) == "Sincere version")
    }

    @Test func formatting() {
        #expect(UIFormat.clock(0) == "0:00")
        #expect(UIFormat.clock(5.9) == "0:05")
        #expect(UIFormat.clock(65) == "1:05")
        #expect(UIFormat.clock(600) == "10:00")
        #expect(UIFormat.clock(-3) == "0:00")
        #expect(UIFormat.clock(.nan) == "0:00")
        #expect(UIFormat.workingHint(inputKind: .video) == "Long screen recordings take a little longer.")
        #expect(UIFormat.workingHint(inputKind: .audio) == "This usually takes a few seconds.")
        #expect(UIFormat.languageOption(LanguageInfo(code: "th", name: "Thai", nativeName: "ไทย")) == "Thai · ไทย")
        #expect(UIFormat.languageOption(LanguageInfo(code: "en", name: "English", nativeName: "English")) == "English")
        #expect(RecorderView.timeText(elapsed: 65, cap: 600) == "1:05 / 10:00")
    }

    @Test func stageAccessibility() {
        #expect(StageListView.accessibilityText(Stage(key: .understanding, label: "Understanding", state: .active)) == "Understanding (in progress)")
        #expect(StageListView.accessibilityText(Stage(key: .received, label: "Received", state: .todo)) == "Received")
    }
}

@Suite("Pickers")
struct PickerTests {
    @Test func toneOptionsAreAutoThenEightTonesWithoutEmoji() {
        let all = ToneOptions.all
        #expect(all.count == 9)
        #expect(all[0].choice == .auto)
        #expect(all[0].label == "Auto")
        #expect(all[0].description == "Match the mood of what you wrote or said.")
        #expect(all.dropFirst().map(\.label) == Tones.all.map(\.label))
        for o in all {
            #expect(!o.label.unicodeScalars.contains { $0.properties.isEmojiPresentation })
        }
        #expect(ToneOptions.label(.tone(.chill)) == "Chill")
    }

    @Test func languageOptionsKeepAnUnknownCode() {
        let langs = Languages.list()
        #expect(LanguageMenu.options(langs, current: "th").map(\.code) == langs.map(\.code))
        let withUnknown = LanguageMenu.options(langs, current: "vi")
        #expect(withUnknown.last?.code == "vi")
        #expect(withUnknown.last?.label == "vi")
    }

    @Test func voiceOptionsKeepAnUnknownVoice() {
        #expect(VoiceMenu.options(Voices.all, current: "Kore").count == Voices.all.count)
        #expect(VoiceMenu.options(Voices.all, current: "Zephyr").last?.label == "Zephyr")
        #expect(VoiceMenu.options(Voices.all, current: "").last?.label == "Default")
    }
}

@Suite("Intent editor")
@MainActor
struct IntentEditorModelTests {
    @Test func unchangedDraftClosesWithoutSaving() async {
        let m = IntentEditorModel(intent: PreviewData.thaiVoiceIntent, whose: .theirs)
        var called = false
        let outcome = await m.save { _ in called = true; return true }
        #expect(outcome == .unchanged)
        #expect(!called)
        #expect(m.error == nil)
    }

    @Test func whitespaceOnlyEditsCountAsUnchanged() async {
        let m = IntentEditorModel(intent: PreviewData.thaiVoiceIntent, whose: .theirs)
        m.draft.gist = "  " + m.draft.gist + "\n"
        #expect(m.hasChanges)
        #expect(await m.save { _ in true } == .unchanged)
    }

    @Test func emptyGistIsRejectedWithItsWording() async {
        let m = IntentEditorModel(intent: PreviewData.thaiVoiceIntent, whose: .theirs)
        m.draft.gist = "   "
        #expect(await m.save { _ in true } == .invalid)
        #expect(m.error == "The gist can't be empty.")
        m.draft.gist = "Fine"
        m.draft.emotion.primary = ""
        #expect(await m.save { _ in true } == .invalid)
        #expect(m.error == "Name the main emotion (for example “neutral”).")
    }

    @Test func savesOnlyChangedFieldsAndDropsBlankItems() async {
        let m = IntentEditorModel(intent: PreviewData.replyIntent, whose: .mine)
        m.draft.gist = "  Coming at 8 now. "
        m.addMustPreserve()
        m.draft.mustPreserve[m.draft.mustPreserve.count - 1] = "8 pm"
        m.addImplied()  // left blank: dropped
        var received: IntentPatch?
        let outcome = await m.save { p in received = p; return true }
        guard case .saved(let patch) = outcome else {
            Issue.record("expected saved, got \(outcome)")
            return
        }
        #expect(patch == received)
        #expect(patch.gist == "Coming at 8 now.")
        #expect(patch.mustPreserve == ["7 pm", "mango sticky rice", "8 pm"])
        #expect(patch.implied == nil)
        #expect(patch.emotion == nil)
        #expect(m.error == nil)
        #expect(!m.saving)
    }

    @Test func failedSaveKeepsTheDraftAndSaysSo() async {
        let m = IntentEditorModel(intent: PreviewData.replyIntent, whose: .mine)
        m.draft.stance.register = .formal
        #expect(await m.save { _ in false } == .failed)
        #expect(m.error == "Couldn't save. Your edits are still here — try again.")
        #expect(m.draft.stance.register == .formal)
        // A later successful save clears the error.
        if case .saved = await m.save({ _ in true }) {} else { Issue.record("expected saved") }
        #expect(m.error == nil)
    }

    @Test func listEditing() {
        let m = IntentEditorModel(intent: PreviewData.thaiVoiceIntent, whose: .theirs)
        let acts = m.draft.speechActs.count
        m.addSpeechAct()
        #expect(m.draft.speechActs.count == acts + 1)
        #expect(m.draft.speechActs.last == SpeechAct(type: .inform, content: "", needsReply: false))
        m.removeSpeechAct(at: 0)
        m.removeSpeechAct(at: 99)  // out of range: ignored
        #expect(m.draft.speechActs.count == acts)
        m.removeImplied(at: 0)
        #expect(m.draft.implied == ["A quick yes would make her happy."])
        m.removeMustPreserve(at: 0)  // empty list: ignored
        #expect(m.draft.mustPreserve.isEmpty)
    }

    @Test func savingFlagIsSetDuringSave() async {
        let m = IntentEditorModel(intent: PreviewData.replyIntent, whose: .mine)
        m.draft.gist = "Changed"
        var sawSaving = false
        _ = await m.save { _ in sawSaving = m.saving; return true }
        #expect(sawSaving)
        #expect(!m.saving)
    }
}

@Suite("Sharing")
struct ShareTests {
    @Test func fileNamesUseToneAndRenderId() {
        let r = PreviewData.replyRender
        #expect(RenderShare.baseName(r) == "reply-affectionate-r_8f2c")
        #expect(RenderShare.audioFileName(r) == "reply-affectionate-r_8f2c.m4a")
        #expect(RenderShare.videoCardFileName(r) == "reply-affectionate-r_8f2c-card.mp4")
    }

    @Test func itemsOnlyWhenThereIsAFile() {
        let r = PreviewData.replyRender
        let audio = URL(fileURLWithPath: "/tmp/a.m4a")
        #expect(RenderShare.audioItem(r, media: .none) == nil)
        #expect(RenderShare.audioItem(r, media: RenderMedia(audioURL: audio))?.kind == .audio)
        #expect(RenderShare.audioItem(PreviewData.audioFailedRender, media: RenderMedia(audioURL: audio)) == nil)
        #expect(RenderShare.videoCardItem(r, media: RenderMedia(audioURL: audio)) == nil)
        let card = RenderShare.videoCardItem(r, media: RenderMedia(videoCardURL: URL(fileURLWithPath: "/tmp/c.mp4")))
        #expect(card?.kind == .videoCard)
        #expect(card?.contentType == .mpeg4Movie)
        #expect(card?.fileName == "reply-affectionate-r_8f2c-card.mp4")
    }

    @Test func missingCardIsBuiltOnlyWhenAsked() async throws {
        let dir = try tempDir()
        let built = dir.appending(path: "rebuilt.mp4")
        let counter = Counter()
        let media = RenderMedia(makeVideoCard: {
            await counter.bump()
            try Data("card".utf8).write(to: built)
            return built
        })
        let item = try #require(RenderShare.videoCardItem(PreviewData.replyRender, media: media))
        #expect(await counter.value == 0)
        let staged = try await item.stagedFile()
        #expect(await counter.value == 1)
        #expect(staged.lastPathComponent == "reply-affectionate-r_8f2c-card.mp4")
        #expect(try Data(contentsOf: staged) == Data("card".utf8))
    }

    @Test func stagingLinksUnderTheReadableName() throws {
        let dir = try tempDir()
        let source = dir.appending(path: "a_123.m4a")
        try Data([1, 2, 3]).write(to: source)
        let staged = try RenderShare.stage(source, as: "reply-warm-abc.m4a", in: dir.appending(path: "Share"))
        #expect(staged.lastPathComponent == "reply-warm-abc.m4a")
        #expect(try Data(contentsOf: staged) == Data([1, 2, 3]))
        // Staging twice never collides.
        let again = try RenderShare.stage(source, as: "reply-warm-abc.m4a", in: dir.appending(path: "Share"))
        #expect(again != staged)
        // Already the right name: shared as is.
        #expect(try RenderShare.stage(source, as: "a_123.m4a", in: dir) == source)
    }

    @Test func missingSourceThrows() {
        #expect(throws: (any Error).self) {
            try RenderShare.stage(URL(fileURLWithPath: "/nonexistent/x.m4a"), as: "y.m4a")
        }
    }
}

actor Counter {
    private(set) var value = 0
    func bump() { value += 1 }
}

func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "TranslateUITests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Audio player")
@MainActor
struct AudioPlayerTests {
    final class FakeEngine: AudioPlaybackEngine {
        var duration: TimeInterval
        var currentTime: TimeInterval = 0
        var isPlaying = false
        var onFinish: (() -> Void)?
        var playResult = true
        var plays = 0
        init(duration: TimeInterval) { self.duration = duration }
        func play() -> Bool { plays += 1; isPlaying = playResult; return playResult }
        func pause() { isPlaying = false }
        func stop() { isPlaying = false }
    }

    func model(duration: TimeInterval = 10, coordinator: AudioPlaybackCoordinator = AudioPlaybackCoordinator()) -> (AudioPlayerModel, FakeEngine) {
        let engine = FakeEngine(duration: duration)
        let m = AudioPlayerModel(url: Fixtures.media("reply.m4a"), coordinator: coordinator) { _ in engine }
        return (m, engine)
    }

    @Test func missingFileSaysSo() {
        let m = AudioPlayerModel(url: URL(fileURLWithPath: "/nonexistent.m4a"))
        #expect(!m.load())
        #expect(m.errorMessage == AudioPlayerModel.missingMessage)
        m.play()
        #expect(!m.isPlaying)
    }

    @Test func undecodableFileSaysPlaybackIsNotAvailable() throws {
        let url = try tempDir().appending(path: "voice.ogg")
        try Data("OggS-not-really".utf8).write(to: url)
        let m = AudioPlayerModel(url: url)
        #expect(!m.load())
        #expect(m.errorMessage == "Playback isn't available for this format.")
    }

    @Test func realFileLoadsWithItsDuration() {
        let m = AudioPlayerModel(url: Fixtures.media("reply.m4a"), coordinator: AudioPlaybackCoordinator())
        #expect(m.load())
        #expect(m.phase == .ready)
        #expect(m.duration > 0.5)
    }

    @Test func playPauseAndFinish() {
        let (m, engine) = model()
        #expect(m.phase == .idle)
        m.togglePlayback()
        #expect(m.phase == .playing)
        #expect(engine.isPlaying)
        engine.currentTime = 4
        m.refresh()
        #expect(m.currentTime == 4)
        #expect(m.fraction == 0.4)
        m.togglePlayback()
        #expect(m.phase == .paused)
        #expect(!engine.isPlaying)
        m.play()
        m.simulateFinish()
        #expect(m.phase == .paused)
        #expect(m.currentTime == 10)
        #expect(engine.currentTime == 0)  // next play starts over
    }

    @Test func playFromTheEndRestarts() {
        let (m, engine) = model()
        m.seek(to: 10)
        m.play()
        #expect(engine.currentTime == 0)
    }

    @Test func engineRefusingToPlayIsAnError() {
        let (m, engine) = model()
        engine.playResult = false
        m.play()
        #expect(m.errorMessage == AudioPlayerModel.unplayableMessage)
    }

    @Test func scrubbingHoldsThePositionUntilRelease() {
        let (m, engine) = model()
        m.play()
        m.beginScrubbing()
        m.scrub(to: 7)
        engine.currentTime = 2
        m.refresh()
        #expect(m.currentTime == 7)  // the finger wins while dragging
        m.endScrubbing()
        #expect(engine.currentTime == 7)
        m.scrub(to: 99)
        #expect(m.currentTime == 10)  // clamped
        m.skip(by: -20)
        #expect(m.currentTime == 0)
    }

    @Test func stopRewinds() {
        let (m, engine) = model()
        m.play()
        engine.currentTime = 3
        m.stop()
        #expect(m.phase == .ready)
        #expect(m.currentTime == 0)
        #expect(engine.currentTime == 0)
    }

    @Test func onlyOnePlaysAtATime() {
        let coordinator = AudioPlaybackCoordinator()
        let (a, ea) = model(coordinator: coordinator)
        let (b, eb) = model(coordinator: coordinator)
        a.play()
        #expect(coordinator.nowPlaying === a)
        b.play()
        #expect(a.phase == .paused)
        #expect(!ea.isPlaying)
        #expect(eb.isPlaying)
        #expect(coordinator.nowPlaying === b)
        b.pause()
        #expect(coordinator.nowPlaying == nil)
    }
}

@Suite("Recorder")
@MainActor
struct RecorderTests {
    @Test func levelHistoryKeepsTheNewestAndClamps() {
        var h = LevelHistory(capacity: 3)
        #expect(h.samples == [0, 0, 0])
        h.append(0.5)
        h.append(2)
        h.append(-1)
        h.append(.nan)
        #expect(h.samples == [1, 0, 0])
        h.append(0.25)
        #expect(h.samples == [0, 0, 0.25])
        h.clear()
        #expect(h.samples == [0, 0, 0])
    }

    @Test func fakeRecorderLifecycle() async throws {
        let r = PreviewRecorder(maxDuration: 600)
        r.animates = false
        try await r.start()
        #expect(r.phase == .recording)
        r.advance(by: 30, level: 0.5)
        #expect(r.elapsed == 30)
        r.pause()
        #expect(r.phase == .paused)
        r.advance(by: 30, level: 0.5)  // paused: no time passes
        #expect(r.elapsed == 30)
        r.resume()
        r.stop()
        guard case .finished(_, let seconds, let limit) = r.phase else {
            Issue.record("expected finished")
            return
        }
        #expect(seconds == 30)
        #expect(!limit)
        r.reset()
        #expect(r.phase == .idle)
    }

    @Test func fakeRecorderStopsAtTheCap() async throws {
        let r = PreviewRecorder(maxDuration: 600)
        r.animates = false
        try await r.start()
        r.advance(by: 601, level: 1)
        guard case .finished(_, let seconds, let limit) = r.phase else {
            Issue.record("expected finished")
            return
        }
        #expect(seconds == 600)
        #expect(limit)
    }

    @Test func fakeRecorderStartError() async {
        let r = PreviewRecorder()
        r.startError = "Microphone access is off."
        await #expect(throws: PreviewRecorderError.self) { try await r.start() }
        #expect(r.phase == .idle)
    }
}

@Suite("Flow layout")
struct FlowLayoutTests {
    @Test func wrapsGreedily() {
        let sizes = [CGSize(width: 40, height: 20), CGSize(width: 40, height: 30), CGSize(width: 40, height: 20)]
        let rows = FlowLayout.arrange(sizes: sizes, maxWidth: 90, spacing: 6)
        #expect(rows.count == 2)
        #expect(rows[0].items.map(\.index) == [0, 1])
        #expect(rows[0].width == 86)
        #expect(rows[0].height == 30)
        #expect(rows[1].items.map(\.index) == [2])
    }

    @Test func oversizedItemGetsItsOwnLine() {
        let rows = FlowLayout.arrange(sizes: [CGSize(width: 10, height: 10), CGSize(width: 200, height: 10)], maxWidth: 100, spacing: 6)
        #expect(rows.count == 2)
        #expect(FlowLayout.arrange(sizes: [], maxWidth: 100, spacing: 6).isEmpty)
    }
}

@Suite("Preview data")
struct PreviewDataTests {
    @Test func samplesAreConsistent() throws {
        #expect(PreviewData.thaiVoiceIntent.sourceLang == "th")
        #expect(!PreviewData.thaiVoiceIntent.tokens.isEmpty)
        #expect(PreviewData.replyRender.romanization != nil)
        #expect(!PreviewData.replyRender.driftNotes.isEmpty)
        #expect(!PreviewData.replyRender.alternates.isEmpty)
        #expect(PreviewData.failedVoiceMessage.status == .failed)
        #expect(PreviewData.understandingVoiceMessage.status == .understanding)
        #expect(Set(PreviewData.messages.map(\.id)).count == PreviewData.messages.count)
        // The sample intents pass Core's validation, so editing them behaves like real data.
        for intent in [PreviewData.thaiVoiceIntent, PreviewData.replyIntent, PreviewData.lowConfidenceIntent] {
            let issues = IntentPatch.issues(in: try JSONValue(encoding: IntentPatch(
                gist: intent.gist, speechActs: intent.speechActs, emotion: intent.emotion, stance: intent.stance,
                implied: intent.implied, mustPreserve: intent.mustPreserve)))
            #expect(issues.isEmpty)
        }
        #expect(PreviewData.contacts.map(\.id).contains(PreviewData.readyReply.contactId ?? ""))
        #expect(TranslateUIModule.dependsOn == ["TranslateCore"])
    }
}
