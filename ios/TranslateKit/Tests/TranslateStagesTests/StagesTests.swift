import Foundation
import Synchronization
import Testing
import TranslateCore
import TranslateStages

/// Answers by label and reports a usage record for every call, like the real providers.
final class ScriptedReasoning: ReasoningProvider {
    let id = "scripted"
    private let answers: Mutex<[String: [String]]>
    private let seen = Mutex<[StructuredRequest]>([])

    init(_ answers: [String: [String]]) { self.answers = Mutex(answers) }

    var calls: [StructuredRequest] { seen.withLock { $0 } }

    func generateJSON(_ request: StructuredRequest) async throws -> Data {
        seen.withLock { $0.append(request) }
        ProviderUsage.record(
            ProviderCallUsage(
                provider: "scripted", label: request.label, model: "m", thinkingLevel: request.effort?.rawValue,
                inputTextTokens: 10, outputTextTokens: 5, milliseconds: 1, attempts: 1, outcome: .success, startedAt: Date()))
        let next = answers.withLock { a -> String? in
            guard var list = a[request.label], !list.isEmpty else { return nil }
            let first = list.removeFirst()
            a[request.label] = list.isEmpty ? [first] : list
            return first
        }
        guard let next else { throw ProviderError("no answer for \(request.label)") }
        if next == "FAIL" { throw ProviderError("down") }
        return Data(next.utf8)
    }
}

final class StubSpeech: SpeechProvider {
    let id = "stub"
    let fail: Bool
    private let seen = Mutex<[SpeechRequest]>([])
    init(fail: Bool = false) { self.fail = fail }
    var calls: [SpeechRequest] { seen.withLock { $0 } }
    func synthesize(_ request: SpeechRequest) async throws -> Data {
        seen.withLock { $0.append(request) }
        if fail { throw ProviderError("tts down") }
        return Data("RIFFfake".utf8)
    }
}

enum Samples {
    static let intent = Intent(
        sourceLang: "th", transcript: "คิดถึงนะ",
        tokens: [Intent.Token(surface: "คิดถึง", romanization: "khít-thǔeng", gloss: "miss")],
        gist: "They miss you.",
        speechActs: [SpeechAct(type: .expressFeeling, content: "misses you", needsReply: false)],
        emotion: Intent.Emotion(primary: "affection", intensity: 2, evidence: "นะ"),
        stance: Intent.Stance(register: .casual, directness: .direct, sincerity: .literal),
        implied: [], culturalNotes: [], mustPreserve: [], ambiguities: [], literalTranslation: "Miss na",
        speakerGender: .female, suggestedTone: .warm, confidence: 0.9)

    static var intentJSON: String { String(decoding: try! JSONValue(encoding: intent).data(), as: UTF8.self) }
    static let render =
        #"{"text":" วันนี้สนุกมาก ","textForSpeech":"วันนี้สนุกมาก","romanization":" wan-níi ","choices":["c"],"alternates":[]}"#

    static func renderInput(target: String = "th", owner: String = "en") throws -> Stages.RenderInput {
        Stages.RenderInput(
            intent: intent, settings: .defaults, owner: try Languages.require(owner), target: try Languages.require(target),
            contact: nil, history: [HistoryEntry(direction: .reply, said: "hi", sent: "สวัสดี", gist: "greeting")],
            tone: .warm, register: .casual, speakerGender: .male, recipientName: "Ploy", voice: "Kore")
    }
}

@Suite struct StagesTests {
    @Test func understandUsesTheConfiguredThinkingLevelAndDropsOwnLanguageTokens() async throws {
        let reasoning = ScriptedReasoning(["understand": [Samples.intentJSON]])
        let stages = Stages(reasoning: reasoning, options: StageOptions(understandEffort: .low))
        let en = try Languages.require("en")
        let intent = try await stages.understand(
            Stages.UnderstandInput(
                direction: .reply, settings: .defaults, source: en, owner: en, target: try Languages.require("th"),
                contact: nil, history: [], text: "I miss you", audio: nil))
        #expect(intent.tokens.isEmpty)
        #expect(reasoning.calls.first?.effort == .low)
        #expect(reasoning.calls.first?.prompt.contains("I miss you") == true)
    }

    @Test func understandKeepsTokensForAForeignLanguage() async throws {
        let reasoning = ScriptedReasoning(["understand": [Samples.intentJSON]])
        let intent = try await Stages(reasoning: reasoning).understand(
            Stages.UnderstandInput(
                direction: .understand, settings: .defaults, source: try Languages.require("th"),
                owner: try Languages.require("en"), target: try Languages.require("en"), contact: nil, history: [],
                text: "คิดถึงนะ", audio: nil))
        #expect(intent.tokens.count == 1)
        #expect(reasoning.calls.first?.effort == nil, "the app default leaves the model's thinking level")
    }

    @Test func invalidOutputIsRetriedOnceThenFails() async throws {
        let reasoning = ScriptedReasoning(["render": [#"{"text":""}"#]])
        await #expect(throws: ProviderError.self) {
            _ = try await Stages(reasoning: reasoning).render(Samples.renderInput(), speech: nil)
        }
        #expect(reasoning.calls.count == 2)
        #expect(reasoning.calls.last?.prompt.contains("Your previous answer was rejected") == true)
    }

    @Test func renderAssemblesTheFieldsAndRecordsEveryCall() async throws {
        let reasoning = ScriptedReasoning([
            "render": [Samples.render], "back-translation": [#"{"backTranslation":"Today was fun"}"#],
            "drift-check": [#"{"driftNotes":["n"]}"#],
        ])
        let speech = StubSpeech()
        let recorder = UsageRecorder()
        let (text, voice) = try await ProviderUsage.$recorder.withValue(recorder) {
            try await Stages(reasoning: reasoning, options: StageOptions(renderEffort: .low))
                .render(Samples.renderInput(), speech: speech)
        }
        #expect(text.text == "วันนี้สนุกมาก")
        #expect(text.romanization == "wan-níi")
        #expect(text.backTranslation == "Today was fun")
        #expect(text.driftNotes == ["n"])
        #expect(voice.wav == Data("RIFFfake".utf8))
        #expect(voice.error == nil)
        #expect(speech.calls.first?.voice == "Kore")
        #expect(speech.calls.first?.lang == "th")
        #expect(Set(recorder.calls.map(\.label)) == ["render", "back-translation", "drift-check"])
        #expect(reasoning.calls.first { $0.label == "render" }?.effort == .low)
        #expect(reasoning.calls.first { $0.label == "drift-check" }?.effort == .low)
    }

    @Test func aFailedCheckBecomesADriftNote() async throws {
        let reasoning = ScriptedReasoning(["render": [Samples.render], "back-translation": ["FAIL"]])
        let (text, voice) = try await Stages(reasoning: reasoning).render(Samples.renderInput(), speech: nil)
        #expect(text.backTranslation == "")
        #expect(text.driftNotes == ["Back-translation unavailable: down"])
        #expect(voice == Stages.SpeechOutcome())
    }

    @Test func speechFailureAndLengthBecomeAudioErrors() async throws {
        let reasoning = ScriptedReasoning([
            "render": [Samples.render], "back-translation": [#"{"backTranslation":"x"}"#], "drift-check": [#"{"driftNotes":[]}"#],
        ])
        let (_, failed) = try await Stages(reasoning: reasoning).render(Samples.renderInput(), speech: StubSpeech(fail: true))
        #expect(failed.wav == nil)
        #expect(failed.error == "Speech generation failed: tts down")
        let (_, long) = try await Stages(reasoning: reasoning, options: StageOptions(maxSpeechCharacters: 3))
            .render(Samples.renderInput(), speech: StubSpeech())
        #expect(long.error == StageMessages.ttsTooLong)
    }

    @Test func sameLanguageSkipsTheChecks() async throws {
        let reasoning = ScriptedReasoning([
            "render": [#"{"text":"Hi there","textForSpeech":"Hi there","romanization":"","choices":[],"alternates":[]}"#]
        ])
        let (text, _) = try await Stages(reasoning: reasoning).render(Samples.renderInput(target: "en"), speech: nil)
        #expect(text.backTranslation == "Hi there")
        #expect(text.romanization == nil)
        #expect(reasoning.calls.count == 1)
    }
}
