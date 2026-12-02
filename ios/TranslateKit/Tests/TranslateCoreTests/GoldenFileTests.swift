import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

/// Every case of every golden file in Fixtures/parity, compared byte for byte. Cases with a null
/// `expected` (new ones) are recorded with NUAN_RECORD_GOLDEN=1; see `GoldenRecorder`.
@Suite struct GoldenFileTests {
    // MARK: prompts

    struct UnderstandInput: Decodable, Sendable {
        let direction: Direction
        let settings: Settings
        let sourceLang: String
        let ownerLang: String
        let targetLang: String
        let contact: Contact?
        let history: [Message]
        let text: String?
        let hasAudio: Bool
    }

    @Test func understandPrompts() throws {
        let file = try Fixtures.parityCases("understand-prompts", input: UnderstandInput.self, expected: ExpectedPrompt?.self)
        #expect(file.cases.count == 120)
        var recorder = GoldenRecorder("understand-prompts")
        for c in file.cases {
            let i = c.input
            let p = Prompts.understand(
                direction: i.direction, settings: i.settings, source: profile(i.sourceLang), owner: profile(i.ownerLang),
                target: profile(i.targetLang), contact: i.contact, history: i.history, text: i.text, hasAudio: i.hasAudio)
            guard let expected = c.expected else { recorder.missing(c.name, p.goldenJSON); continue }
            expectBytes(p.system, expected.system, "\(c.name) system")
            expectBytes(p.prompt, expected.prompt, "\(c.name) prompt")
        }
        try recorder.finish()
        #expect(file.cases.contains { $0.loneSurrogateReplaced == true })
    }

    struct RenderInput: Decodable, Sendable {
        let intent: Intent
        let settings: Settings
        let ownerLang: String
        let targetLang: String
        let contact: Contact?
        let history: [Message]
        let tone: ToneID
        let register: Register
        let speakerGender: SpeakerGender
    }

    @Test func renderPrompts() throws {
        let file = try Fixtures.parityCases("render-prompts", input: RenderInput.self, expected: ExpectedPrompt?.self)
        #expect(file.cases.count == 137)
        var recorder = GoldenRecorder("render-prompts")
        for c in file.cases {
            let i = c.input
            let p = Prompts.render(
                intent: i.intent, settings: i.settings, owner: profile(i.ownerLang), target: profile(i.targetLang),
                contact: i.contact, history: i.history, tone: i.tone, register: i.register, speakerGender: i.speakerGender)
            guard let expected = c.expected else { recorder.missing(c.name, p.goldenJSON); continue }
            expectBytes(p.system, expected.system, "\(c.name) system")
            expectBytes(p.prompt, expected.prompt, "\(c.name) prompt")
        }
        try recorder.finish()
        #expect(file.cases.filter { $0.loneSurrogateReplaced == true }.count == 4)
    }

    struct GuidanceInput: Decodable, Sendable {
        let lang: String
        let speakerGender: SpeakerGender
        let register: Register
        let tone: ToneID
        let contact: Contact?
    }

    @Test func renderGuidance() throws {
        let file = try Fixtures.parityCases("render-guidance", input: GuidanceInput.self, expected: String?.self)
        #expect(file.cases.count == 190)
        var recorder = GoldenRecorder("render-guidance")
        for c in file.cases {
            let i = c.input
            let ctx = RenderContext(speakerGender: i.speakerGender, register: i.register, tone: i.tone, contact: i.contact)
            let actual = profile(i.lang).renderGuidance(ctx)
            guard let expected = c.expected else { recorder.missing(c.name, .string(actual)); continue }
            expectBytes(actual, expected, c.name)
        }
        try recorder.finish()
    }

    struct BackTranslationInput: Decodable, Sendable {
        let text: String
        let fromLang: String
        let toLang: String
        let recipientName: String?
    }

    @Test func backTranslationPrompts() throws {
        let file = try Fixtures.parityCases("back-translation-prompts", input: BackTranslationInput.self, expected: ExpectedPrompt?.self)
        #expect(file.cases.count == 12)
        var recorder = GoldenRecorder("back-translation-prompts")
        for c in file.cases {
            let i = c.input
            let p = Prompts.backTranslation(text: i.text, from: profile(i.fromLang), to: profile(i.toLang), recipientName: i.recipientName)
            guard let expected = c.expected else { recorder.missing(c.name, p.goldenJSON); continue }
            expectBytes(p.system, expected.system, "\(c.name) system")
            expectBytes(p.prompt, expected.prompt, "\(c.name) prompt")
        }
        try recorder.finish()
    }

    struct DriftInput: Decodable, Sendable {
        let intent: Intent
        let text: String
        let backTranslation: String
        let tone: ToneID
        let register: Register
        let ownerLang: String
        let targetLang: String
    }

    @Test func driftPrompts() throws {
        let file = try Fixtures.parityCases("drift-prompts", input: DriftInput.self, expected: ExpectedPrompt?.self)
        #expect(file.cases.count == ToneID.allCases.count + 4)
        var recorder = GoldenRecorder("drift-prompts")
        for c in file.cases {
            let i = c.input
            let p = Prompts.drift(
                intent: i.intent, text: i.text, backTranslation: i.backTranslation, tone: i.tone, register: i.register,
                owner: profile(i.ownerLang), target: profile(i.targetLang))
            guard let expected = c.expected else { recorder.missing(c.name, p.goldenJSON); continue }
            expectBytes(p.system, expected.system, "\(c.name) system")
            expectBytes(p.prompt, expected.prompt, "\(c.name) prompt")
        }
        try recorder.finish()
    }

    // MARK: speech, tones, stages

    struct SpeechInput: Decodable, Sendable {
        let lang: String
        let text: String
    }

    @Test func speechText() throws {
        let file = try Fixtures.parityCases("speech-text", input: SpeechInput.self, expected: String?.self)
        #expect(file.cases.count == 44)
        var recorder = GoldenRecorder("speech-text")
        for c in file.cases {
            let actual = Languages.prepareSpeechText(c.input.text, for: profile(c.input.lang))
            guard let expected = c.expected else { recorder.missing(c.name, .string(actual)); continue }
            expectBytes(actual, expected, c.name)
        }
        try recorder.finish()
    }

    struct TTSInput: Decodable, Sendable {
        let tone: ToneID
        let register: Register
    }

    @Test func ttsStyle() throws {
        let file = try Fixtures.parityCases("tts-style", input: TTSInput.self, expected: String.self)
        #expect(file.cases.count == ToneID.allCases.count * Register.allCases.count)
        for c in file.cases {
            expectBytes(Tones.ttsStyle(for: c.input.tone, register: c.input.register), c.expected, c.name)
        }
    }

    struct StagesInput: Decodable, Sendable {
        let direction: Direction
        let inputKind: InputKind
        let status: MessageStatus
        let hasIntent: Bool
        let hasRenders: Bool
        let hasAudioMedia: Bool
        let renderPending: Bool
    }

    @Test func stages() throws {
        let file = try Fixtures.parityCases("stages", input: StagesInput.self, expected: [Stage].self)
        #expect(file.cases.count == 480)
        for c in file.cases {
            let i = c.input
            let got = Progress.stages(
                direction: i.direction, inputKind: i.inputKind, status: i.status, hasIntent: i.hasIntent,
                hasRenders: i.hasRenders, hasAudioMedia: i.hasAudioMedia, renderPending: i.renderPending)
            #expect(got == c.expected, "\(c.name)")
            // The Message-based entry point agrees.
            let m = Message(
                id: "m", direction: i.direction, sourceLang: "th", targetLang: "en", inputKind: i.inputKind,
                audioMediaId: i.hasAudioMedia ? "media-1" : nil, status: i.status, intent: i.hasIntent ? Sample.ployIntent : nil,
                renders: i.hasRenders ? [Sample.render("m", .warm)] : [], createdAt: "2026-01-01T00:00:00.000Z")
            #expect(Progress.stages(for: m, renderPending: i.renderPending) == c.expected, "\(c.name) via Message")
        }
    }

    // MARK: JSON

    @Test func jsonString() throws {
        let file = try Fixtures.parityCases("json-string", input: String.self, expected: String.self)
        #expect(file.cases.count == 5)
        for c in file.cases {
            expectBytes(JSONText.quote(c.input), c.expected, c.name)
            expectBytes(JSONValue.string(c.input).stringify(), c.expected, "\(c.name) via JSONValue")
        }
    }

    struct SchemaInput: Decodable, Sendable {
        let resource: String
    }

    @Test func schemasCompact() throws {
        let file = try Fixtures.parityCases("schemas-compact", input: SchemaInput.self, expected: String.self)
        #expect(file.cases.count == ModelSchema.allCases.count)
        for c in file.cases {
            let schema = try #require(ModelSchema(rawValue: c.name))
            #expect(c.input.resource == "Schemas/\(schema.rawValue).json")
            #expect(schema.compactJSON == Data(c.expected.utf8), "\(c.name)")
            // The pretty resource is exactly the compact schema re-serialized with a 2-space indent.
            let pretty = try String(contentsOf: schema.url, encoding: .utf8)
            expectBytes(try JSONValue(parsing: schema.compactJSON).stringify(indent: 2) + "\n", pretty, "\(c.name) pretty")
        }
    }

    // MARK: catalog

    @Test func catalog() throws {
        let catalog = try fixtureJSON("catalog")
        func same(_ actual: JSONValue, _ key: String) {
            expectBytes(actual.stringify(indent: 2), catalog[key]?.stringify(indent: 2) ?? "<missing>", key)
        }
        same(try JSONValue(encoding: Tones.all), "tones")
        same(.string(Tones.defaultTone.rawValue), "defaultTone")
        same(.object(JSONObject(Register.allCases.map { ($0.rawValue, .string(Tones.registerDescription($0))) })), "registerDescriptions")
        same(try JSONValue(encoding: Languages.speechTags), "speechTags")
        same(try JSONValue(encoding: Voices.all), "voices")
        same(.string(Voices.defaultVoice), "defaultVoice")
        same(try JSONValue(encoding: Settings.defaults), "defaultSettings")
        let languages: [JSONValue] = Languages.all.map { p in
            .object([
                "code": .string(p.code), "name": .string(p.name), "nativeName": .string(p.nativeName),
                "needsRomanization": .bool(p.needsRomanization), "voiceSampleText": .string(p.voiceSampleText),
                "understandingGuidance": .string(p.understandingGuidance), "tokenGuidance": .string(p.tokenGuidance),
                "speechGuidance": .string(p.speechGuidance),
            ])
        }
        if GoldenRecorder.isRecording, catalog["languages"] != .array(languages) {
            let url = GoldenRecorder.sourceURL("catalog")
            var root = try #require(try JSONValue(parsing: Data(contentsOf: url)).objectValue)
            root["languages"] = .array(languages)
            try Data((JSONValue.object(root).stringify(indent: 2) + "\n").utf8).write(to: url)
        } else {
            same(.array(languages), "languages")
        }
    }

    /// Recording rewrites whole golden files; that must leave every existing byte as it was.
    @Test func goldenFilesRoundTripByteForByte() throws {
        for name in [
            "understand-prompts", "render-prompts", "render-guidance", "back-translation-prompts", "drift-prompts", "speech-text",
            "catalog",
        ] {
            let raw = try Data(contentsOf: Fixtures.parity(name))
            expectBytes(try JSONValue(parsing: raw).stringify(indent: 2) + "\n", String(decoding: raw, as: UTF8.self), name)
        }
    }
}
