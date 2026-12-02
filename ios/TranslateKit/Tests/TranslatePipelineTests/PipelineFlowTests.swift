import Foundation
import Testing
import TranslateCore
import TranslateGemini
import TranslateMedia
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

/// End-to-end pipeline flows with fake providers: create, understand, render, media input, edits,
/// refusals and failures.
@Suite("Pipeline flows")
struct PipelineFlowTests {
    @Test func textUnderstandEndsReadyWithIntentAndNoRender() async throws {
        let h = try Harness()
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "คิดถึงเหมือนกันนะ"))
        #expect(created.sourceLang == "th")
        #expect(created.targetLang == "en")
        #expect(created.inputKind == .text)
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.error == nil)
        #expect(m.intent?.gist == "She misses you too.")
        #expect(m.intent?.tokens.isEmpty == false)  // th != owner en: learner tokens kept
        #expect(m.renders.isEmpty)
        #expect(h.reasoning.calls.map(\.label) == ["understand"])
        #expect(await h.runner.lastOutcome(created.id) == .finished)
    }

    @Test func retriesOnceOnInvalidOutputWithTheExactSentence() async throws {
        let h = try Harness()
        h.reasoning.script("understand", .json(#"{"gist":42}"#))
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        let calls = h.reasoning.calls
        #expect(calls.count == 2)
        let summary = ValidationError(issues: Intent.issues(in: try JSONValue(parsing: #"{"gist":42}"#))).summary
        #expect(summary.hasPrefix("sourceLang: Invalid input: expected string, received undefined"))
        #expect(
            calls[1].prompt == calls[0].prompt + "\n\nYour previous answer was rejected: \(summary). "
                + "Return a single JSON object that matches the schema exactly.")
        #expect(calls[1].system == calls[0].system)
    }

    @Test func providerInvalidJSONIsRetriedThenTwiceInvalidFails() async throws {
        let h = try Harness()
        h.reasoning.script(
            "understand", .fail(ProviderError("Model returned invalid JSON (understand)", retryable: true)), .json("{}"))
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        let m = try await h.settled(created.id)
        #expect(m.status == .failed)
        let calls = h.reasoning.calls
        #expect(calls.count == 2)
        #expect(calls[1].prompt.hasSuffix("Your previous answer was rejected: Model returned invalid JSON (understand). Return a single JSON object that matches the schema exactly."))
        let summary = ValidationError(issues: Intent.issues(in: .object(JSONObject()))).summary
        #expect(m.error == "The model returned an invalid understand result twice (\(summary)).")
    }

    @Test func replyAutoRendersTextSpeechBackTranslationAudioAndCard() async throws {
        let h = try Harness()
        let created = try await h.create(CreateMessageInput(direction: .reply, text: "I had such a good day", tone: .tone(.warm)))
        #expect(created.sourceLang == "en")
        #expect(created.targetLang == "th")
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.error == nil)
        #expect(m.intent?.tokens.isEmpty == true)  // source == owner language
        try #require(m.renders.count == 1)
        let r = m.renders[0]
        #expect(r.tone == .warm)
        #expect(r.toneAuto == nil)
        #expect(r.register == .casual)
        #expect(r.targetLang == "th")
        #expect(r.text == "วันนี้สนุกมากเลย 555")
        #expect(r.backTranslation == "Today was so much fun haha")
        #expect(r.driftNotes == [])
        #expect(r.textForSpeech == "วันนี้สนุกมาก <laugh>")
        #expect(r.romanization == "wan-níi sà-nùk mâak loei")
        #expect(r.audioError == nil)
        #expect(h.speech.callCount == 1)
        let speech = try #require(h.speech.calls.first)
        #expect(speech.text == "วันนี้สนุกมาก <laugh>")
        #expect(speech.style == Tones.ttsStyle(for: .warm, register: .casual))
        #expect(speech.voice == Voices.defaultVoice)
        #expect(speech.lang == "th")

        let audioId = try #require(r.audioMediaId)
        let cardId = try #require(r.videoCardMediaId)
        let audio = try #require(try h.env.media.resolve(audioId))
        #expect(audio.mime == "audio/mp4")
        #expect(audio.size > 0)
        let card = try #require(try h.env.media.resolve(cardId))
        #expect(card.mime == "video/mp4")
        #expect(card.size > 0)

        // The back-translation call sees only the rendered text.
        let bt = try #require(h.reasoning.calls("back-translation").first)
        #expect(bt.prompt.contains("วันนี้สนุกมากเลย 555"))
        #expect(!(bt.prompt + bt.system).contains("I had"))
        #expect(bt.effort == .low)
        #expect(h.reasoning.calls.map(\.label).sorted() == ["back-translation", "drift-check", "render", "understand"])
        #expect(try h.row(m.id).pendingRenderJSON == nil)
    }

    @Test func confirmIntentFirstStopsAfterIntentThenManualRenderKeepsTextWhenTTSFails() async throws {
        let h = try Harness(speech: FakeSpeech(failure: ProviderError("tts down")))
        try h.settings { $0.confirmIntentFirst = true }
        let created = try await h.create(CreateMessageInput(direction: .reply, text: "I had fun", tone: .tone(.playful)))
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.renders.isEmpty)
        #expect(try h.row(m.id).pendingRenderJSON == nil)
        #expect(h.reasoning.calls.map(\.label) == ["understand"])

        let patched = try h.pipeline.patchIntent(m.id, IntentPatch(gist: "edited gist"))
        #expect(patched.intentEdited)
        #expect(patched.intent?.gist == "edited gist")

        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "th", tone: .tone(.playful), register: .polite))
        let after = try await h.settled(m.id)
        try #require(after.renders.count == 1)
        let r = after.renders[0]
        #expect(r.tone == .playful)
        #expect(r.register == .polite)
        #expect(r.audioMediaId == nil)
        #expect(r.videoCardMediaId == nil)
        #expect(r.audioError == "Speech generation failed: tts down")
        #expect(after.error == nil)
        // The render prompt used the edited intent.
        #expect(try #require(h.reasoning.calls("render").first).prompt.contains("edited gist"))
    }

    @Test func screenRecordingKeepsOnlyTheM4AAndDeletesTheOriginal() async throws {
        let h = try Harness()
        let file = try h.inbox(copying: try await TestMedia.movie(seconds: 1, audio: .tone))
        let created = try await h.create(CreateMessageInput(direction: .understand), file: file)
        #expect(created.inputKind == .video)
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.error == nil)
        let audioId = try #require(m.audioMediaId)
        #expect(h.files(in: h.paths.inbox).isEmpty)
        #expect(h.files(in: h.paths.tmp).isEmpty)
        #expect(h.mediaFiles() == ["source/\(audioId).m4a"])
        let understand = try #require(h.reasoning.calls("understand").first)
        #expect(understand.audio?.mimeType == "audio/mp4")
        #expect(try h.row(m.id).pendingInputPath == nil)
    }

    @Test func rejectsVideoWithoutAudioAndCleansUpTheFile() async throws {
        let h = try Harness()
        let file = try h.inbox(copying: try await TestMedia.movie(seconds: 1, audio: .none))
        let message = await thrownMessage { try await h.create(CreateMessageInput(direction: .understand), file: file) }
        #expect(message == "This video has no audio track, so there is nothing to translate.")
        #expect(h.files(in: h.paths.inbox).isEmpty)
        #expect(try h.db.messages.list().isEmpty)
        #expect(h.reasoning.calls.isEmpty)
    }

    @Test func silentTrackFailsBeforeAnyModelCall() async throws {
        let h = try Harness()
        let file = try h.inbox(copying: try await TestMedia.movie(seconds: 1, audio: .silent))
        let created = try await h.create(CreateMessageInput(direction: .understand), file: file)
        let m = try await h.settled(created.id)
        #expect(m.status == .failed)
        #expect(m.error == MediaMessages.silent)
        #expect(m.audioMediaId != nil)  // stored before the check
        #expect(h.files(in: h.paths.inbox).isEmpty)
        #expect(h.reasoning.calls.isEmpty)
        #expect(await h.runner.lastOutcome(m.id) == .failed(MediaMessages.silent))
    }

    @Test func contactLanguageAndRegisterDriveDefaultsListFilterAndDelete() async throws {
        let h = try Harness()
        let c = try h.contact(register: .intimate)
        let created = try await h.create(CreateMessageInput(direction: .reply, contactId: c.id, text: "hi", tone: .tone(.warm)))
        let m = try await h.settled(created.id)
        #expect(m.renders.first?.register == .intimate)
        let other = try await h.create(CreateMessageInput(direction: .understand, text: "other"))
        await h.runner.settleAll()
        #expect(try h.db.messages.list(contactId: c.id).map(\.id) == [m.id])
        #expect(!h.mediaFiles().isEmpty)

        try await h.pipeline.deleteMessage(m.id)
        #expect(h.mediaFiles().isEmpty)
        #expect(try h.db.messages.get(m.id) == nil)
        #expect(try h.db.mediaRows.forMessage(m.id).isEmpty)
        await expectPipelineError(.notFound, "Message not found") { try await h.pipeline.deleteMessage(m.id) }
        #expect(try h.db.messages.get(other.id) != nil)
    }

    @Test func unknownContactAndEmptyInputAreRefused() async throws {
        let h = try Harness()
        await expectPipelineError(.invalid, "Unknown contactId.") {
            try await h.create(CreateMessageInput(direction: .understand, contactId: "nope", text: "x"))
        }
        await expectPipelineError(.invalid, "Provide text or an audio/video file.") {
            try await h.create(CreateMessageInput(direction: .understand, text: "   "))
        }
        await expectPipelineError(.invalid, "Unsupported language \"xx\". Supported: \(Languages.all.map(\.code).joined(separator: ", "))") {
            try await h.create(CreateMessageInput(direction: .understand, sourceLang: "xx", text: "x"))
        }
        #expect(try h.db.messages.list().isEmpty)
    }

    @Test func audioReplyWithoutToneAutoRendersWithFallbackTone() async throws {
        let h = try Harness()
        let file = try h.inbox(copying: Fixtures.media("source.m4a"))
        let created = try await h.create(CreateMessageInput(direction: .reply), file: file)
        #expect(created.inputKind == .audio)
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        try #require(m.renders.count == 1)
        #expect(m.renders[0].tone == .warm)
        #expect(m.renders[0].toneAuto == true)
    }

    @Test func toneAutoUsesTheIntentsSuggestedTone() async throws {
        let h = try Harness()
        try h.settings { $0.confirmIntentFirst = true }
        let created = try await h.create(CreateMessageInput(direction: .reply, text: "I had fun", wantAudio: false))
        let m = try await h.settled(created.id)
        _ = try h.db.messages.update(m.id) { row in
            var intent = row.intent!
            intent.suggestedTone = .excited
            row.intent = intent
        }
        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "th", tone: .auto, wantAudio: false))
        let first = try await h.settled(m.id).renders.last
        #expect(first?.tone == .excited)
        #expect(first?.toneAuto == true)
        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "th", tone: .tone(.sincere), wantAudio: false))
        let second = try await h.settled(m.id).renders.last
        #expect(second?.tone == .sincere)
        #expect(second?.toneAuto == nil)
        #expect(h.speech.callCount == 0)

        // Suggested tone from the model itself.
        let h2 = try Harness(reasoning: FakeReasoning(suggestedTone: .playful))
        let auto = try await h2.settled(try await h2.create(CreateMessageInput(direction: .reply, text: "I had fun", wantAudio: false)).id)
        #expect(auto.renders.first?.tone == .playful)
        #expect(auto.renders.first?.toneAuto == true)
    }

    @Test func audioPrecedenceRequestThenContactThenSettings() async throws {
        let h = try Harness()
        let quiet = try h.contact(wantAudio: false)
        let loud = try h.contact(name: "Ploy", wantAudio: true)
        func reply(_ contactId: String?, _ wantAudio: Bool?) async throws -> Render {
            let created = try await h.create(
                CreateMessageInput(direction: .reply, contactId: contactId, text: "I had fun", wantAudio: wantAudio))
            return try #require(try await h.settled(created.id).renders.first)
        }
        #expect(try await reply(quiet.id, nil).audioMediaId == nil)
        #expect(try await reply(quiet.id, true).audioMediaId != nil)
        #expect(try await reply(loud.id, false).audioMediaId == nil)
        #expect(try await reply(nil, nil).audioMediaId != nil)
        try h.settings { $0.defaultWantAudio = false }
        #expect(try await reply(nil, nil).audioMediaId == nil)
        #expect(try await reply(loud.id, nil).audioMediaId != nil)
        #expect(h.speech.callCount == 3)

        // Manual renders follow the same chain.
        let base = try await h.create(CreateMessageInput(direction: .reply, contactId: quiet.id, text: "I had fun"))
        _ = try await h.settled(base.id)
        try await h.pipeline.requestRender(base.id, RenderRequest(targetLang: "th", tone: .tone(.warm)))
        #expect(try await h.settled(base.id).renders.last?.audioMediaId == nil)
        try await h.pipeline.requestRender(base.id, RenderRequest(targetLang: "th", tone: .tone(.warm), wantAudio: true))
        let last = try #require(try await h.settled(base.id).renders.last)
        #expect(last.audioMediaId != nil)
        #expect(try h.db.messages.renders(for: base.id).count == 3)
    }

    @Test func contactOriginReachesUnderstandAndRenderButNotBackTranslationOrDrift() async throws {
        let h = try Harness()
        let c = try h.contact(origin: "Pattaya, originally from Udon Thani")
        _ = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, contactId: c.id, text: "บ่เป็นหยังเด้อ")).id)
        _ = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, contactId: c.id, text: "I had fun", wantAudio: false)).id)
        let understand = try #require(h.reasoning.calls("understand").first)
        #expect(understand.prompt.contains("From / lives in: Pattaya, originally from Udon Thani"))
        #expect(understand.system.contains("Expect regional vocabulary"))
        let render = try #require(h.reasoning.calls("render").first)
        #expect(render.prompt.contains("Udon Thani"))
        #expect(render.system.contains("Do NOT imitate the contact's regional dialect"))
        let bt = try #require(h.reasoning.calls("back-translation").first)
        #expect((bt.system + bt.prompt).range(of: #"Udon|Pattaya|regional"#, options: [.regularExpression, .caseInsensitive]) == nil)
        // Back-translation addresses the recipient by name for replies.
        #expect(bt.system.contains("The message is written TO a person called \"Mew\""))
        let drift = try #require(h.reasoning.calls("drift-check").first)
        #expect((drift.system + drift.prompt).range(of: #"Udon|Pattaya"#, options: [.regularExpression, .caseInsensitive]) == nil)
    }

    @Test func historyHoldsTheSixMostRecentExchangesWithThePerson() async throws {
        let h = try Harness()
        let c = try h.contact()
        for i in 0..<8 {
            _ = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, contactId: c.id, text: "m\(i)")).id)
        }
        _ = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, contactId: c.id, text: "last")).id)
        let prompt = try #require(h.reasoning.calls("understand").last).prompt
        #expect(prompt.components(separatedBy: "\n- THEM: ").count - 1 == 6)
        #expect(prompt.contains("\"m2\""))
        #expect(!prompt.contains("\"m1\""))
    }

    @Test func patchIntentValidatesAndRefusesWithoutIntent() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        await expectPipelineError(.conflict, "The intent is not ready yet.") {
            _ = try h.pipeline.patchIntent(created.id, IntentPatch(gist: "g"))
        }
        h.reasoning.release()
        _ = try await h.settled(created.id)
        let bad = Intent.Emotion(primary: "joy", intensity: 4, evidence: "")
        await expectPipelineError(.invalid, "emotion.intensity: Too big: expected number to be <=3") {
            _ = try h.pipeline.patchIntent(created.id, IntentPatch(emotion: bad))
        }
        await expectPipelineError(.notFound, "Message not found") {
            _ = try h.pipeline.patchIntent("nope", IntentPatch(gist: "g"))
        }
        let ok = try h.pipeline.patchIntent(created.id, IntentPatch(gist: "new", mustPreserve: ["8 pm"]))
        #expect(ok.intent?.gist == "new")
        #expect(ok.intent?.mustPreserve == ["8 pm"])
        #expect(ok.intentEdited)
    }

    @Test func reunderstandRefusalsAndSmartRetry() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        await expectPipelineError(.conflict, "This message is still being processed.") {
            try await h.pipeline.reunderstand(created.id)
        }
        h.reasoning.release()
        _ = try await h.settled(created.id)
        try await h.pipeline.reunderstand(created.id, smart: true)
        let again = try await h.settled(created.id)
        #expect(again.status == .ready)
        #expect(h.reasoning.calls("understand").map(\.smart) == [false, true])
        await expectPipelineError(.notFound, "Message not found") { try await h.pipeline.reunderstand("nope") }

        // Source audio purged by retention.
        let audio = try await h.create(CreateMessageInput(direction: .understand), file: try h.inbox(copying: Fixtures.media("source.m4a")))
        let am = try await h.settled(audio.id)
        try h.db.mediaRows.markPurged(try #require(am.audioMediaId))
        await expectPipelineError(.gone, PipelineMessages.sourceAudioPurged) { try await h.pipeline.reunderstand(am.id) }

        // The original is gone before it was processed.
        let gone = try h.insertAbandoned(
            NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .audio,
                       inputText: nil, pendingInputPath: "Inbox/missing.m4a"),
            status: .failed)
        await expectPipelineError(.gone, "The original file is gone (it was removed before it could be processed). Please share it again.") {
            try await h.pipeline.reunderstand(gone)
        }
    }

    @Test func requestRenderRefusals() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        await expectPipelineError(.conflict, "The intent is not ready yet.") {
            try await h.pipeline.requestRender(created.id, RenderRequest(targetLang: "th", tone: .auto))
        }
        h.reasoning.release()
        _ = try await h.settled(created.id)
        await expectPipelineError(.notFound, "Message not found") {
            try await h.pipeline.requestRender("nope", RenderRequest(targetLang: "th", tone: .auto))
        }
        await expectPipelineError(.invalid, "Unsupported language \"zz\". Supported: \(Languages.all.map(\.code).joined(separator: ", "))") {
            try await h.pipeline.requestRender(created.id, RenderRequest(targetLang: "zz", tone: .auto))
        }
        h.reasoning.hold("render")
        try await h.pipeline.requestRender(created.id, RenderRequest(targetLang: "th", tone: .auto, wantAudio: false))
        await expectPipelineError(.conflict, "This message is still being processed.") {
            try await h.pipeline.requestRender(created.id, RenderRequest(targetLang: "th", tone: .auto))
        }
        h.reasoning.release()
        let m = try await h.settled(created.id)
        // Re-rendering someone else's message keeps their voice (speaker gender from the intent).
        #expect(m.renders.count == 1)
        #expect(try #require(h.reasoning.calls("render").first).system.contains("a female non-native"))
    }

    @Test func automaticRenderFailureIsReportedOnTheMessage() async throws {
        let h = try Harness()
        h.reasoning.script("render", .json("{}"), .json("{}"))
        let created = try await h.create(CreateMessageInput(direction: .reply, text: "I had fun"))
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.renders.isEmpty)
        let summary = ValidationError(issues: RenderDraft.issues(in: .object(JSONObject()))).summary
        #expect(m.error == "Automatic render failed: The model returned an invalid render result twice (\(summary)).")
        #expect(try h.row(m.id).pendingRenderJSON == nil)

        // A manual render that fails reports the plain message; a later success clears it.
        h.reasoning.script("render", .fail(ProviderError("Model API error 500 (render): boom")))
        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "th", tone: .auto, wantAudio: false))
        #expect(try await h.settled(m.id).error == "Model API error 500 (render): boom")
        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "th", tone: .auto, wantAudio: false))
        let ok = try await h.settled(m.id)
        #expect(ok.error == nil)
        #expect(ok.renders.count == 1)
    }

    @Test func backTranslationAndDriftFailuresDoNotFailTheRender() async throws {
        let h = try Harness()
        h.reasoning.script("drift-check", .fail(ProviderError("drift down")))
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun", wantAudio: false)).id)
        #expect(m.renders.first?.driftNotes == ["Drift check unavailable: drift down"])
        #expect(m.renders.first?.backTranslation == "Today was so much fun haha")

        h.reasoning.script("back-translation", .fail(ProviderError("bt down")))
        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "th", tone: .auto, wantAudio: false))
        let r = try #require(try await h.settled(m.id).renders.last)
        #expect(r.backTranslation == "")
        #expect(r.driftNotes == ["Back-translation unavailable: bt down"])

        // Owner language == target language: no back-translation call at all.
        let before = h.reasoning.calls.count
        try await h.pipeline.requestRender(m.id, RenderRequest(targetLang: "en", tone: .auto, wantAudio: false))
        let same = try #require(try await h.settled(m.id).renders.last)
        #expect(same.backTranslation == "วันนี้สนุกมากเลย 555")
        #expect(h.reasoning.calls.dropFirst(before).map(\.label) == ["render"])
    }

    @Test func speechTextOverTheLimitGetsAnAudioErrorWithoutACall() async throws {
        let h = try Harness(options: PipelineOptions(maxSpeechCharacters: 5))
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun")).id)
        #expect(m.renders.first?.audioError == "Text is too long for speech generation.")
        #expect(m.renders.first?.audioMediaId == nil)
        #expect(h.speech.callCount == 0)
    }
}
