import Foundation

// Model output shapes and the frozen JSON Schemas sent as the response format.

/// Stage 2 output: the rendered message.
public struct RenderDraft: ModelOutput, Codable, Hashable {
    public var text: String
    public var textForSpeech: String
    public var romanization: String
    public var choices: [String]
    public var alternates: [Render.Alternate]

    public init(text: String, textForSpeech: String, romanization: String, choices: [String], alternates: [Render.Alternate]) {
        self.text = text
        self.textForSpeech = textForSpeech
        self.romanization = romanization
        self.choices = choices
        self.alternates = alternates
    }

    public static let validationShape: ValidationShape = .object([
        .init("text", .string(minLength: 1)),
        .init("textForSpeech", .string(minLength: 1)),
        .init("romanization", .string()),
        .init("choices", .array(.string())),
        .init("alternates", .array(.object([.init("label", .string()), .init("text", .string())]))),
    ])
}

/// Stage 3 output.
public struct BackTranslation: ModelOutput, Codable, Hashable {
    public var backTranslation: String

    public init(backTranslation: String) { self.backTranslation = backTranslation }

    public static let validationShape: ValidationShape = .object([.init("backTranslation", .string(minLength: 1))])
}

/// Drift check output.
public struct DriftCheck: ModelOutput, Codable, Hashable {
    public var driftNotes: [String]

    public init(driftNotes: [String]) { self.driftNotes = driftNotes }

    public static let validationShape: ValidationShape = .object([.init("driftNotes", .array(.string()))])
}

/// The four model JSON Schemas, shipped as frozen resources (`Resources/Schemas`). Tests check them
/// against the validation shapes and the golden copies in Tests/Fixtures/parity/schemas.
public enum ModelSchema: String, CaseIterable, Sendable {
    /// Intent, with `suggestedTone` required (the model must always pick one).
    case intent
    case render
    case backTranslation = "back-translation"
    case drift

    /// The resource file (pretty-printed, as exported).
    public var url: URL {
        guard let url = Bundle.module.url(forResource: rawValue, withExtension: "json", subdirectory: "Schemas") else {
            fatalError("TranslateCore is missing its Schemas/\(rawValue).json resource")
        }
        return url
    }

    /// `JSON.stringify(schema)`: the exact bytes to embed as the response format
    /// (`StructuredRequest.schemaJSON`).
    public var compactJSON: Data { Self.compact[self]! }

    private static let compact: [ModelSchema: Data] = Dictionary(
        uniqueKeysWithValues: allCases.map { schema in
            do {
                return (schema, try JSONValue(parsing: Data(contentsOf: schema.url)).data())
            } catch {
                fatalError("TranslateCore schema \(schema.rawValue) is unreadable: \(error)")
            }
        })
}
