import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

/// Byte-for-byte comparison (Swift `==` on String uses canonical equivalence, which is too loose).
/// On a mismatch, reports the first differing UTF-8 offset with context.
func expectBytes(
    _ actual: String, _ expected: String, _ label: @autoclosure () -> String,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let a = Array(actual.utf8)
    let e = Array(expected.utf8)
    guard a != e else { return }
    let i = zip(a, e).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(a.count, e.count)
    func around(_ bytes: [UInt8]) -> String {
        let lo = max(0, i - 80)
        let hi = min(bytes.count, i + 80)
        return String(decoding: bytes[lo..<hi], as: UTF8.self).debugDescription
    }
    Issue.record(
        "\(label()): differs at UTF-8 offset \(i) (lengths \(a.count) vs expected \(e.count))\n  actual:   \(around(a))\n  expected: \(around(e))",
        sourceLocation: sourceLocation)
}

func profile(_ code: String) -> any LanguageProfile {
    guard let p = Languages.get(code) else { fatalError("no language \(code)") }
    return p
}

/// Raw fixture file as an ordered JSON value.
func fixtureJSON(_ name: String) throws -> JSONValue {
    try JSONValue(parsing: Data(contentsOf: Fixtures.parity(name)))
}

// MARK: - Sample data

enum Sample {
    static let replyIntent = Intent(
        sourceLang: "en",
        transcript: "I get off around 7! Mookata sounds perfect, I'm starving too. Meet at the usual place at 7:30?",
        tokens: [],
        gist: "You finish around 7, you're happily in for mookata, and you suggest meeting at your usual spot at 7:30.",
        speechActs: [
            SpeechAct(type: .inform, content: "You finish work around 7", needsReply: false),
            SpeechAct(type: .invite, content: "Meet at the usual place at 7:30", needsReply: true),
        ],
        emotion: .init(primary: "happy", intensity: 2, evidence: "Exclamation mark, “sounds perfect”, “starving too”."),
        stance: .init(register: .intimate, directness: .direct, sincerity: .literal),
        implied: ["You're glad she asked."],
        culturalNotes: [],
        mustPreserve: ["around 7", "7:30", "the usual place"],
        ambiguities: [],
        literalTranslation: "I get off around 7! Mookata sounds perfect, I'm starving too. Meet at the usual place at 7:30?",
        speakerGender: .male,
        suggestedTone: .excited,
        confidence: 0.93)

    static let ployIntent = Intent(
        sourceLang: "th",
        transcript: "พี่ วันนี้เลิกงานกี่โมงอ่ะ",
        gist: "She asks when you finish work today.",
        speechActs: [SpeechAct(type: .ask, content: "When you finish work", needsReply: true)],
        emotion: .init(primary: "playful", intensity: 2, evidence: "อ่ะ"),
        stance: .init(register: .casual, directness: .direct, sincerity: .playful),
        literalTranslation: "Older sibling, today finish work what time?",
        speakerGender: .female,
        suggestedTone: .playful,
        confidence: 0.86)

    static func render(_ messageId: String, _ tone: ToneID) -> Render {
        Render(
            id: "r-\(tone.rawValue)", messageId: messageId, targetLang: "th", tone: tone, register: .intimate,
            text: "เจอกันที่เดิมทุ่มครึ่งนะ", textForSpeech: "เจอกันที่เดิมทุ่มครึ่งนะ", backTranslation: "See you at the usual place at 7:30.",
            createdAt: "2026-01-01T10:00:00.000Z")
    }

    /// "m-ploy": an understood screen recording.
    static let ploy = Message(
        id: "m-ploy", contactId: "c-ploy", direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .video,
        audioMediaId: "src-ploy", status: .ready, intent: ployIntent, createdAt: "2026-01-01T10:00:00.000Z")

    /// "m-reply": a text reply with two renders.
    static let reply = Message(
        id: "m-reply", contactId: "c-ploy", direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .text,
        inputText: replyIntent.transcript, status: .ready, intent: replyIntent,
        renders: [render("m-reply", .affectionate), render("m-reply", .direct)], createdAt: "2026-01-01T10:00:00.000Z")

    static let mew = Contact(
        id: "c1", name: "Mew", lang: "th", gender: .female, relativeAge: .younger, relationship: "friend",
        origin: "Pattaya, originally from Udon Thani", defaultRegister: .casual, defaultWantAudio: true, notes: "")

    /// A bare intent with almost nothing filled in.
    static let hiIntent = Intent(
        sourceLang: "en", transcript: "hi", tokens: [], gist: "hi", speechActs: [],
        emotion: .init(primary: "joy", intensity: 2, evidence: ""),
        stance: .init(register: .casual, directness: .direct, sincerity: .literal),
        implied: [], culturalNotes: [], mustPreserve: [], ambiguities: [], literalTranslation: "hi", speakerGender: .male,
        confidence: 0.9)
}

extension Message {
    func with(_ change: (inout Message) -> Void) -> Message {
        var m = self
        change(&m)
        return m
    }
}

// MARK: - Recording golden cases

/// Golden cases whose `expected` is null (new cases, e.g. for a new language) fail the test, or,
/// with `NUAN_RECORD_GOLDEN=1` in the environment, get the current output written into the source
/// fixture file. Read what was recorded before committing it.
struct GoldenRecorder {
    static var isRecording: Bool { ProcessInfo.processInfo.environment["NUAN_RECORD_GOLDEN"] == "1" }

    /// The fixture in the source tree (not the copy in the test bundle).
    static func sourceURL(_ name: String, filePath: String = #filePath) -> URL {
        URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/parity/\(name).json")
    }

    let fixture: String
    private(set) var values: [String: JSONValue] = [:]

    init(_ fixture: String) { self.fixture = fixture }

    mutating func missing(_ caseName: String, _ value: JSONValue, sourceLocation: SourceLocation = #_sourceLocation) {
        if Self.isRecording {
            values[caseName] = value
        } else {
            Issue.record(
                "\(fixture) \(caseName): no expected value. Record it with NUAN_RECORD_GOLDEN=1 ios/scripts/test.sh mac --filter GoldenFileTests",
                sourceLocation: sourceLocation)
        }
    }

    /// Writes the recorded values into the cases with a null `expected`.
    func finish() throws {
        guard !values.isEmpty else { return }
        let url = Self.sourceURL(fixture)
        guard var root = try JSONValue(parsing: Data(contentsOf: url)).objectValue, var cases = root["cases"]?.arrayValue else {
            Issue.record("\(fixture): not a golden file")
            return
        }
        for (i, c) in cases.enumerated() {
            guard var o = c.objectValue, let name = o["name"]?.stringValue, let value = values[name], o["expected"] == .null else { continue }
            o["expected"] = value
            cases[i] = .object(o)
        }
        root["cases"] = .array(cases)
        try Data((JSONValue.object(root).stringify(indent: 2) + "\n").utf8).write(to: url)
    }
}

extension Prompt {
    /// As a golden file stores it.
    var goldenJSON: JSONValue { .object(["system": .string(system), "prompt": .string(prompt)]) }
}
