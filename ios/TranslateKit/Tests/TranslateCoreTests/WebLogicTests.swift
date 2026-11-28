import Foundation
import Testing
import TranslateCore

// Ports of web/src/lib/progress.test.ts, intentPatch.test.ts and replyDefaults.test.ts, plus format.ts.

@Suite struct ProgressTests {
    let ploy = Sample.ploy
    let reply = Sample.reply

    @Test func workInProgressIsNotSettled() {
        #expect(!Progress.isSettled(ploy.with { $0.status = .understanding; $0.intent = nil }, confirmIntentFirst: false))
    }

    @Test func readyUnderstandAndFailedAreSettled() {
        #expect(Progress.isSettled(ploy, confirmIntentFirst: false))
        #expect(Progress.isSettled(ploy.with { $0.status = .failed }, confirmIntentFirst: false))
    }

    @Test func readyReplyWithoutRendersWaitsForAutoRender() {
        let fresh = reply.with { $0.renders = [] }
        #expect(Progress.awaitingAutoRender(fresh, confirmIntentFirst: false))
        #expect(!Progress.isSettled(fresh, confirmIntentFirst: false, waitedForRender: 1))
        #expect(Progress.isSettled(fresh, confirmIntentFirst: false, waitedForRender: Progress.autoRenderWait + 0.001))
    }

    @Test func noWaitWhenConfirmedFirstOrEdited() {
        let fresh = reply.with { $0.renders = [] }
        #expect(!Progress.awaitingAutoRender(fresh, confirmIntentFirst: true))
        #expect(!Progress.awaitingAutoRender(fresh.with { $0.intentEdited = true }, confirmIntentFirst: false))
    }

    func states(_ m: Message, _ pending: Bool = false) -> [String] {
        Progress.stages(for: m, renderPending: pending).map { "\($0.key.rawValue):\($0.state.rawValue)" }
    }

    @Test func showsExtractionForMedia() {
        #expect(
            states(ploy.with { $0.status = .extractingAudio; $0.intent = nil })
                == ["received:done", "extracting_audio:active", "understanding:todo"])
    }

    @Test func skipsExtractionForTextAndAddsRenderingForReplies() {
        #expect(
            states(reply.with { $0.status = .understanding; $0.intent = nil; $0.renders = [] })
                == ["received:done", "understanding:active", "rendering:todo"])
        #expect(states(reply.with { $0.renders = [] }, true) == ["received:done", "understanding:done", "rendering:active"])
        #expect(states(reply) == ["received:done", "understanding:done", "rendering:done"])
    }

    @Test func marksTheFailingStage() {
        #expect(
            states(ploy.with { $0.status = .failed; $0.intent = nil; $0.audioMediaId = nil })
                == ["received:done", "extracting_audio:failed", "understanding:todo"])
        #expect(
            states(ploy.with { $0.status = .failed; $0.intent = nil })
                == ["received:done", "extracting_audio:done", "understanding:failed"])
    }

    @Test func statusLabels() {
        #expect(MessageStatus.extractingAudio.label == "Extracting audio")
        #expect(MessageStatus.queued.label == "Waiting")
    }
}

@Suite struct IntentPatchTests {
    let intent = Sample.replyIntent

    @Test func nilWhenNothingChanged() throws {
        #expect(try IntentPatch.build(original: intent, draft: IntentDraft(intent)) == nil)
    }

    @Test func onlyChangedFieldsTrimmedWithBlanksDropped() throws {
        var d = IntentDraft(intent)
        d.gist = "  You'll be there at 8 instead.  "
        d.mustPreserve = ["8:00", "  ", "the usual place "]
        #expect(
            try IntentPatch.build(original: intent, draft: d)
                == IntentPatch(gist: "You'll be there at 8 instead.", mustPreserve: ["8:00", "the usual place"]))
    }

    @Test func dropsEmptySpeechActsAndKeepsEmotionEdits() throws {
        var d = IntentDraft(intent)
        d.speechActs.append(SpeechAct(type: .thank, content: "   ", needsReply: false))
        d.emotion.intensity = 3
        var emotion = intent.emotion
        emotion.intensity = 3
        #expect(try IntentPatch.build(original: intent, draft: d) == IntentPatch(emotion: emotion))
    }

    @Test func rejectsEmptyGist() {
        var d = IntentDraft(intent)
        d.gist = " "
        #expect(throws: IntentEditError(message: "The gist can't be empty.")) { try IntentPatch.build(original: intent, draft: d) }
    }

    @Test func rejectsEmptyEmotionAndOutOfRangeValues() {
        var d = IntentDraft(intent)
        d.emotion.primary = "\u{00A0}"
        #expect(throws: IntentEditError(message: "Name the main emotion (for example “neutral”).")) {
            try IntentPatch.build(original: intent, draft: d)
        }
        d = IntentDraft(intent)
        d.emotion.intensity = 4
        #expect(throws: IntentEditError(message: "Too big: expected number to be <=3")) {
            try IntentPatch.build(original: intent, draft: d)
        }
    }

    @Test func applyingAPatch() {
        let patched = intent.applying(IntentPatch(gist: "new", implied: []))
        #expect(patched.gist == "new")
        #expect(patched.implied == [])
        #expect(patched.mustPreserve == intent.mustPreserve)
    }
}

@Suite struct ReplyDefaultsTests {
    func settings(_ register: Register, _ audio: Bool) -> Settings {
        var s = Settings.defaults
        s.defaultRegister = register
        s.defaultWantAudio = audio
        return s
    }

    func contact(_ register: Register, _ audio: Bool) -> Contact {
        var c = Sample.mew
        c.defaultRegister = register
        c.defaultWantAudio = audio
        return c
    }

    @Test func fallsBackToSettingsWithoutAPerson() {
        #expect(ReplyDefaults(contact: nil, settings: settings(.casual, true)) == ReplyDefaults(tone: .auto, register: .casual, wantAudio: true))
        #expect(ReplyDefaults(contact: nil, settings: settings(.formal, false)) == ReplyDefaults(tone: .auto, register: .formal, wantAudio: false))
    }

    @Test func personBeatsSettings() {
        #expect(
            ReplyDefaults(contact: contact(.polite, false), settings: settings(.casual, true))
                == ReplyDefaults(tone: .auto, register: .polite, wantAudio: false))
        #expect(
            ReplyDefaults(contact: contact(.intimate, true), settings: settings(.formal, false))
                == ReplyDefaults(tone: .auto, register: .intimate, wantAudio: true))
    }

    @Test func toneAlwaysStartsOnAuto() {
        #expect(ReplyDefaults(contact: contact(.formal, true), settings: settings(.casual, true)).tone == .auto)
        #expect(ReplyDefaults(contact: nil, settings: settings(.casual, true)).tone == .auto)
    }
}

@Suite struct FormatTests {
    let languages = Languages.list()

    @Test func languageName() {
        #expect(Format.languageName("th", languages: languages) == "Thai")
        #expect(Format.languageName("TH-th", languages: languages) == "Thai")
        #expect(Format.languageName("ja", languages: languages) == "JA")
    }

    @Test func relativeTime() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        let now = Timestamp.date(from: "2026-03-10T12:00:00.000Z")!
        func rel(_ iso: String) -> String { Format.relativeTime(iso, now: now, calendar: cal, locale: locale) }
        #expect(rel("2026-03-10T11:59:30.000Z") == "just now")
        #expect(rel("2026-03-10T12:05:00.000Z") == "just now")  // future clamps to 0
        #expect(rel("2026-03-10T11:55:00.000Z") == "5 min ago")
        #expect(rel("2026-03-10T10:00:00.000Z") == "2 h ago")
        #expect(rel("2026-03-09T01:00:00.000Z") == "yesterday")
        #expect(rel("2026-03-04T09:00:00.000Z") == "Mar 4")
        #expect(rel("2025-03-04T09:00:00.000Z") == "Mar 4, 2025")
        #expect(rel("not a date") == "")
    }

    @Test func messageSummary() {
        #expect(Format.messageSummary(Sample.ploy) == Sample.ployIntent.gist)
        let bare = Sample.reply.with { $0.intent = nil }
        #expect(Format.messageSummary(bare) == Sample.reply.renders[0].text)
        let failed = Message(id: "f", direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .audio, status: .failed, createdAt: "")
        #expect(Format.messageSummary(failed) == "Failed")
        #expect(Format.messageSummary(failed.with { $0.error = "Boom" }) == "Boom")
        #expect(Format.messageSummary(failed.with { $0.status = .queued }) == "Voice message")
        #expect(Format.messageSummary(failed.with { $0.status = .queued; $0.inputKind = .video }) == "Screen recording")
    }

    @Test func registerLabels() {
        #expect(Register.polite.label == "Polite")
        #expect(Register.polite.hintSentence == "Acquaintances, elders")
    }
}
