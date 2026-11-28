import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

// Model decoding/validation and the JSON layer. Expected issue strings use zod 4.6.7's wording
// (`${path.join(".") || "(root)"}: ${message}`), which `ValidationIssue` reproduces.

@Suite struct ValidationTests {
    func issues<T: ModelOutput>(_ type: T.Type, _ json: String) throws -> String {
        do {
            _ = try T.validated(from: Data(json.utf8))
            return "OK"
        } catch {
            return error.issues.map(\.description).joined(separator: "; ")
        }
    }

    static let validIntent = """
        {"sourceLang":"th","transcript":"","tokens":[],"gist":"","speechActs":[],"emotion":{"primary":"","intensity":2,"evidence":""},
        "stance":{"register":"casual","directness":"direct","sincerity":"literal"},"implied":[],"culturalNotes":[],"mustPreserve":[],
        "ambiguities":[],"literalTranslation":"","speakerGender":"male","confidence":0.5}
        """

    @Test func emptyObjectListsEveryRequiredField() throws {
        #expect(
            try issues(Intent.self, "{}")
                == "sourceLang: Invalid input: expected string, received undefined; transcript: Invalid input: expected string, received undefined; tokens: Invalid input: expected array, received undefined; gist: Invalid input: expected string, received undefined; speechActs: Invalid input: expected array, received undefined; emotion: Invalid input: expected object, received undefined; stance: Invalid input: expected object, received undefined; implied: Invalid input: expected array, received undefined; culturalNotes: Invalid input: expected array, received undefined; mustPreserve: Invalid input: expected array, received undefined; ambiguities: Invalid input: expected array, received undefined; literalTranslation: Invalid input: expected string, received undefined; speakerGender: Invalid option: expected one of \"male\"|\"female\"|\"neutral\"; confidence: Invalid input: expected number, received undefined"
        )
    }

    @Test func rootTypes() throws {
        #expect(try issues(Intent.self, "null") == "(root): Invalid input: expected object, received null")
        #expect(try issues(Intent.self, "[]") == "(root): Invalid input: expected object, received array")
        #expect(try issues(Intent.self, "\"x\"") == "(root): Invalid input: expected object, received string")
    }

    @Test func renderDraftIssues() throws {
        #expect(
            try issues(RenderDraft.self, #"{"text":"","textForSpeech":5,"romanization":"","choices":["a",1],"alternates":[{"label":"x"}],"extra":1}"#)
                == "text: Too small: expected string to have >=1 characters; textForSpeech: Invalid input: expected string, received number; choices.1: Invalid input: expected string, received number; alternates.0.text: Invalid input: expected string, received undefined"
        )
        #expect(try issues(BackTranslation.self, #"{"backTranslation":""}"#) == "backTranslation: Too small: expected string to have >=1 characters")
        #expect(try issues(DriftCheck.self, #"{"driftNotes":null}"#) == "driftNotes: Invalid input: expected array, received null")
    }

    @Test func nestedIntentIssuesInSchemaOrder() throws {
        let json = """
            {"sourceLang":"t","transcript":"","tokens":[],"gist":"","speechActs":[{"type":"nope","content":"","needsReply":"yes"}],
            "emotion":{"primary":"","intensity":2.5,"evidence":""},"stance":{"register":"x","directness":"direct","sincerity":"literal"},
            "implied":[],"culturalNotes":[],"mustPreserve":[],"ambiguities":[{"span":"","readings":[],"chosen":1.5}],"literalTranslation":"",
            "speakerGender":"male","confidence":1.5,"suggestedTone":"auto","audioQualityNotes":null}
            """
        #expect(
            try issues(Intent.self, json)
                == "sourceLang: Too small: expected string to have >=2 characters; speechActs.0.type: Invalid option: expected one of \"inform\"|\"ask\"|\"request\"|\"invite\"|\"apologize\"|\"thank\"|\"tease\"|\"complain\"|\"reassure\"|\"refuse\"|\"greet\"|\"express_feeling\"|\"other\"; speechActs.0.needsReply: Invalid input: expected boolean, received string; emotion.intensity: Invalid input: expected int, received number; stance.register: Invalid option: expected one of \"intimate\"|\"casual\"|\"polite\"|\"formal\"; ambiguities.0.chosen: Invalid input: expected int, received number; suggestedTone: Invalid option: expected one of \"warm\"|\"chill\"|\"excited\"|\"playful\"|\"affectionate\"|\"sincere\"|\"reassuring\"|\"direct\"; confidence: Too big: expected number to be <=1; audioQualityNotes: Invalid input: expected string, received null"
        )
    }

    @Test func numberBounds() throws {
        func intent(intensity: String, confidence: String = "0.5", tokens: String = "[]") -> String {
            Self.validIntent
                .replacingOccurrences(of: #""intensity":2"#, with: "\"intensity\":\(intensity)")
                .replacingOccurrences(of: #""confidence":0.5"#, with: "\"confidence\":\(confidence)")
                .replacingOccurrences(of: #""tokens":[]"#, with: "\"tokens\":\(tokens)")
        }
        #expect(
            try issues(Intent.self, intent(intensity: "0", confidence: "-1"))
                == "emotion.intensity: Too small: expected number to be >=1; confidence: Too small: expected number to be >=0")
        #expect(
            try issues(Intent.self, intent(intensity: "4", tokens: #"[{"surface":1}]"#))
                == "tokens.0.surface: Invalid input: expected string, received number; tokens.0.romanization: Invalid input: expected string, received undefined; tokens.0.gloss: Invalid input: expected string, received undefined; emotion.intensity: Too big: expected number to be <=3"
        )
        #expect(
            try issues(Intent.self, intent(intensity: "1152921504606846976"))
                == "emotion.intensity: Too big: expected int to be <=9007199254740991; emotion.intensity: Too big: expected number to be <=3")
        #expect(try issues(Intent.self, intent(intensity: "0.5")) == "emotion.intensity: Invalid input: expected int, received number")
    }

    @Test func toleratesWhatZodTolerates() throws {
        // Optional fields absent, unknown keys, integral floats.
        let json = Self.validIntent.replacingOccurrences(of: #""intensity":2"#, with: #""intensity":2.0,"extra":true"#)
        let intent = try Intent.validated(from: Data(json.utf8))
        #expect(intent.emotion.intensity == 2)
        #expect(intent.suggestedTone == nil)
        #expect(intent.audioQualityNotes == nil)
        let draft = try RenderDraft.validated(
            from: Data(#"{"text":"x","textForSpeech":"y","romanization":"","choices":[],"alternates":[{"label":"a","text":"b","z":1}],"q":1}"#.utf8))
        #expect(draft.alternates == [Render.Alternate(label: "a", text: "b")])
    }

    @Test func invalidJSONIsOneRootIssue() {
        #expect(throws: ValidationError.self) { try DriftCheck.validated(from: Data("{".utf8)) }
        do {
            _ = try DriftCheck.validated(from: Data("not json".utf8))
        } catch {
            #expect(error.issues.count == 1)
            #expect(error.summary.hasPrefix("(root): Invalid JSON"))
        }
    }

    @Test func summaryQuotesFirstFive() throws {
        do {
            _ = try Intent.validated(from: Data("{}".utf8))
            Issue.record("expected failure")
        } catch {
            #expect(error.issues.count == 14)
            #expect(error.summary.components(separatedBy: "; ").count == 5)
            #expect(error.summary.hasPrefix("sourceLang: Invalid input"))
        }
    }

    @Test func fixtureIntentsValidate() throws {
        // Every intent embedded in the render fixtures passes validation and round-trips.
        let file = try fixtureJSON("render-prompts")
        for c in file["cases"]?.arrayValue ?? [] {
            let raw = try #require(c["input"]?["intent"])
            let intent = try Intent.validated(from: raw)
            #expect(try JSONValue(encoding: intent) == raw)
        }
    }
}

@Suite struct CodingTests {
    @Test func wireSpellings() throws {
        #expect(try JSONValue(encoding: MessageStatus.extractingAudio) == .string("extracting_audio"))
        #expect(try JSONValue(encoding: SpeechAct.Kind.expressFeeling) == .string("express_feeling"))
        #expect(try JSONValue(encoding: ToneChoice.auto) == .string("auto"))
        #expect(try JSONValue(encoding: ToneChoice.tone(.chill)) == .string("chill"))
        #expect(try JSONDecoder().decode([ToneChoice].self, from: Data(#"["auto","warm"]"#.utf8)) == [.auto, .tone(.warm)])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ToneChoice.self, from: Data(#""loud""#.utf8)) }
        #expect(ToneChoice.allCases.count == 9)
    }

    @Test func messageRoundTripsTheStoredShape() throws {
        // A stored message (with a legacy connectorId) decodes; encoding writes nulls for nullable
        // fields and keeps the stored key order.
        let cases = try fixtureJSON("understand-prompts")["cases"]?.arrayValue ?? []
        let historyCase = try #require(cases.first { $0["name"] == .string("understand.history.withOrigin") })
        let history = try #require(historyCase["input"]?["history"]?[1])
        let message = try JSONDecoder().decode(Message.self, from: history.data())
        #expect(message.renders.count == 1)
        var expected = history.objectValue!
        expected["connectorId"] = nil
        let encoded = try JSONValue(encoding: message)
        #expect(encoded.stringify() == JSONValue.object(expected).stringify())
        #expect(try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(message)) == message)
    }

    @Test func contactFillsDefaultsAndDropsUnknownKeys() throws {
        let c = try JSONDecoder().decode(
            Contact.self,
            from: Data(
                #"{"id":"c","name":"N","lang":"th","gender":"male","relativeAge":"peer","relationship":"","defaultRegister":"polite","notes":"","defaultTone":"warm"}"#
                    .utf8))
        #expect(c.origin == "")
        #expect(c.defaultWantAudio == true)
        #expect(
            try c.jsonString()
                == #"{"id":"c","name":"N","lang":"th","gender":"male","relativeAge":"peer","relationship":"","origin":"","defaultRegister":"polite","defaultWantAudio":true,"notes":""}"#
        )
        #expect(Contact(id: "c", c.input) == c)
    }

    @Test func settingsMergeOverDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"ownerLang":"th","retentionDays":0}"#.utf8))
        var expected = Settings.defaults
        expected.ownerLang = "th"
        expected.retentionDays = 0
        #expect(s == expected)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Settings.self, from: Data(#"{"retentionDays":-1}"#.utf8)) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Settings.self, from: Data(#"{"ownerGender":"x"}"#.utf8)) }
    }

    @Test func renderRequestSmartDefaultsFalse() throws {
        let r = try JSONDecoder().decode(RenderRequest.self, from: Data(#"{"targetLang":"th","tone":"auto"}"#.utf8))
        #expect(r == RenderRequest(targetLang: "th", tone: .auto))
        #expect(try r.jsonString() == #"{"targetLang":"th","tone":"auto","smart":false}"#)
    }

    @Test func timestamps() {
        let d = Date(timeIntervalSince1970: 1_767_261_600.5)
        #expect(Timestamp.string(from: d) == "2026-01-01T10:00:00.500Z")
        #expect(Timestamp.date(from: "2026-01-01T10:00:00.500Z") == d)
        #expect(Timestamp.date(from: "2026-01-01T10:00:00Z") == Date(timeIntervalSince1970: 1_767_261_600))
    }
}

@Suite struct JSONTests {
    @Test func numbersFormatLikeJavaScript() {
        let cases: [(Double, String)] = [
            (0, "0"), (-0.0, "0"), (1, "1"), (-3, "-3"), (0.82, "0.82"), (0.1 + 0.2, "0.30000000000000004"),
            (1e21, "1e+21"), (1e20, "100000000000000000000"), (1.2345678901234568e20, "123456789012345680000"),
            (1e-6, "0.000001"), (1e-7, "1e-7"), (1.5e-7, "1.5e-7"), (2.5e300, "2.5e+300"), (9007199254740992, "9007199254740992"), (4.5e15 + 0.5, "4500000000000000.5"),
            (.infinity, "null"), (.nan, "null"), (123.456, "123.456"), (-0.000001234, "-0.000001234"),
        ]
        for (v, s) in cases { #expect(JSONText.number(v) == s, "\(v)") }
    }

    @Test func stringifyMatchesJavaScriptLayout() throws {
        let v: JSONValue = .object([
            "a": .array([]), "b": .object(JSONObject()), "c": .array([.number(1), .object(["d": .null])]), "e": .bool(true),
        ])
        #expect(v.stringify() == #"{"a":[],"b":{},"c":[1,{"d":null}],"e":true}"#)
        #expect(
            v.stringify(indent: 2) == """
                {
                  "a": [],
                  "b": {},
                  "c": [
                    1,
                    {
                      "d": null
                    }
                  ],
                  "e": true
                }
                """)
    }

    @Test func parserKeepsOrderAndJavaScriptDuplicateSemantics() throws {
        let v = try JSONValue(parsing: #" {"z":1,"a":[true,false,null,"é😀\/"],"z":2} "#)
        #expect(v.objectValue?.keys == ["z", "a"])
        #expect(v["z"] == .number(2))
        #expect(v["a"]?[3] == .string("é😀/"))
        #expect(try JSONValue(parsing: #""\ud83d x""#) == .string("\u{FFFD} x"))
        for bad in ["", "{", "[1,]", "{\"a\" 1}", "01", "1.", "\"\u{01}\"", "tru", "1 2", "{\"a\":1,}"] {
            #expect(throws: JSONParseError.self, "\(bad.debugDescription)") { try JSONValue(parsing: bad) }
        }
    }

    @Test func encoderOmitsNilOptionalsAndKeepsOrder() throws {
        struct S: Encodable {
            var zeta = 1
            var alpha: String? = nil
            var mid = [2.5]
            var inner = Inner()
            struct Inner: Encodable {
                var y = "y"
                var x = Optional<Int>.none
            }
        }
        #expect(try S().jsonString() == #"{"zeta":1,"mid":[2.5],"inner":{"y":"y"}}"#)
    }

    @Test func utf16Slicing() {
        #expect(JSString.slice("a😀b", 0, 2) == "a\u{FFFD}")
        #expect(JSString.slice("a😀b", 0, 3) == "a😀")
        #expect(JSString.slice("abc", 1) == "bc")
        #expect(JSString.slice("abc", -2) == "bc")
        #expect(JSString.slice("abc", 2, 1) == "")
    }

    @Test func javaScriptTrim() {
        #expect(JSString.trim("\u{FEFF}\u{A0} x \u{2028}\u{3000}") == "x")
        #expect(JSString.trim("\u{85}x") == "\u{85}x")  // NEL is not whitespace in JavaScript
        #expect(JSString.collapseWhitespace("a \n\t b\u{2003}c") == "a b c")
    }

    @Test func byteComparisonCatchesCanonicallyEqualStrings() {
        // Swift's String == treats these as equal; the byte comparison helper must not.
        #expect("é" == "e\u{301}")
        withKnownIssue { expectBytes("é", "e\u{301}", "nfc vs nfd") }
    }
}
