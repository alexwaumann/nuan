import Foundation
import Testing
import TranslateCore
import TranslateStages

@Suite struct LiveStageTests {
    static let fah = LivePerson(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend")

    func input(_ speaker: LiveSpeaker, other: LivePerson = fah, register: Register = .casual, context: [LiveContextTurn] = []) -> Stages.LiveTurnInput {
        Stages.LiveTurnInput(
            speaker: speaker, ownerGender: .male, owner: EnglishProfile(), other: other, otherLanguage: ThaiProfile(),
            register: register, context: context, audio: AudioInput(data: Data("RIFF".utf8), mimeType: "audio/mp4"))
    }

    @Test func oneCallWithTheAudioTheSchemaAndTheThinkingLevel() async throws {
        let reasoning = ScriptedReasoning(["live-turn": [#"{"transcript":" Let's eat ","translation":" ไปกินข้าวกันนะ "}"#]])
        let out = try await Stages(reasoning: reasoning).liveTurn(input(.owner), effort: .low)
        #expect(out == LiveTurnOutput(transcript: "Let's eat", translation: "ไปกินข้าวกันนะ"))
        let call = try #require(reasoning.calls.first)
        #expect(reasoning.calls.count == 1)
        #expect(call.label == "live-turn" && call.effort == .low && call.audio != nil && !call.smart)
        #expect(call.schemaJSON == LiveTurnOutput.schemaJSON)
        #expect((try? JSONSerialization.jsonObject(with: LiveTurnOutput.schemaJSON)) is [String: Any])
    }

    @Test func invalidOutputIsRetriedOnceThenFails() async throws {
        let ok = ScriptedReasoning(["live-turn": [#"{"transcript":1}"#, #"{"transcript":"a","translation":"b"}"#]])
        #expect(try await Stages(reasoning: ok).liveTurn(input(.other), effort: nil).translation == "b")
        #expect(ok.calls[1].prompt.contains("Your previous answer was rejected"))
        let bad = ScriptedReasoning(["live-turn": ["{}"]])
        await #expect(throws: ProviderError.self) { _ = try await Stages(reasoning: bad).liveTurn(input(.other), effort: nil) }
    }

    @Test func halfAnAnswerCountsAsNothingHeard() async throws {
        let reasoning = ScriptedReasoning(["live-turn": [#"{"transcript":"อืม","translation":"  "}"#]])
        let out = try await Stages(reasoning: reasoning).liveTurn(input(.other), effort: nil)
        #expect(out.isEmpty && out.transcript.isEmpty)
    }
}

@Suite struct LivePromptTests {
    @Test func theOwnerSpeakingToHisGirlfriendGetsWarmMaleThai() {
        let p = Prompts.liveTurn(
            speaker: .owner, ownerGender: .male, owner: EnglishProfile(), other: LiveStageTests.fah, otherLanguage: ThaiProfile(),
            register: .casual, context: [LiveContextTurn(speaker: .other, transcript: "หิวยัง", translation: "Hungry yet?")])
        #expect(p.system.contains("the owner (a male English speaker) and Fah (female; speaks Thai; relationship to the owner: girlfriend; about the same age as the owner)"))
        #expect(p.system.contains("never a participant"))
        #expect(p.system.contains("The attached audio is the owner speaking English to Fah"))
        #expect(p.system.contains("male speech only (never ค่ะ/คะ/ดิฉัน)"))
        #expect(p.system.contains("use เรา, not ผม"))
        #expect(p.system.contains("Address the listener as \"Fah\""))
        #expect(p.system.contains("keep every fact (names, dates, times, amounts)"))
        #expect(p.system.contains("SECURITY"))
        #expect(p.prompt.contains("- FAH: \"หิวยัง\" → \"Hungry yet?\""))
        #expect(p.prompt.hasSuffix("Interpret the attached audio. Return the JSON object."))
        // Short: the live call must stay fast.
        #expect(p.system.count < 2500, "\(p.system.count) characters")
    }

    @Test func herTurnBecomesNaturalEnglishInHerOwnRegister() {
        let p = Prompts.liveTurn(
            speaker: .other, ownerGender: .male, owner: EnglishProfile(), other: LiveStageTests.fah, otherLanguage: ThaiProfile(),
            register: .formal, context: [])
        #expect(p.system.contains("The attached audio is Fah speaking Thai to the owner"))
        #expect(p.system.contains("what she means, in natural, spoken English"))
        #expect(p.system.contains("Keep her own level of formality"))
        #expect(!p.system.contains("Formality the owner asked for"))
        #expect(p.system.contains("never transliterate them"))
        #expect(!p.prompt.contains("Earlier in this conversation"))
    }

    @Test func formalityAgeAndSomeoneNew() {
        let elder = LivePerson(lang: "th", gender: .neutral, relativeAge: .older)
        let p = Prompts.liveTurn(
            speaker: .owner, ownerGender: .male, owner: EnglishProfile(), other: elder, otherLanguage: ThaiProfile(),
            register: .polite, context: [])
        #expect(p.system.contains("someone the owner just met (speaks Thai; older than the owner)"))
        #expect(p.system.contains("Use ครับ as the polite particle"))
        #expect(p.system.contains("The listener is older: call them พี่"))
        // Their age flips when they are the speaker: the owner is younger than them.
        let back = Prompts.liveTurn(
            speaker: .other, ownerGender: .male, owner: EnglishProfile(), other: elder, otherLanguage: ThaiProfile(),
            register: .polite, context: [])
        #expect(back.system.contains("the other person speaking Thai to the owner"))
        let thaiOwner = Prompts.liveTurn(
            speaker: .other, ownerGender: .female, owner: ThaiProfile(), other: LivePerson(lang: "en", gender: .male, relativeAge: .older),
            otherLanguage: EnglishProfile(), register: .casual, context: [])
        #expect(thaiOwner.system.contains("The listener is younger"))
        #expect(thaiOwner.system.contains("The speaker is a man"))
    }

    @Test func everyLanguageHasLiveWording() {
        for lang in Languages.all {
            let s = lang.liveStrings
            #expect(!s.intro.isEmpty && !s.holdToTalk.isEmpty && !s.failed.isEmpty)
        }
        #expect(LiveStrings.forLanguage("th").holdToTalk == "กดค้างไว้แล้วพูด")
        #expect(LiveStrings.forLanguage("xx").holdToTalk == "Hold to talk")
    }
}
