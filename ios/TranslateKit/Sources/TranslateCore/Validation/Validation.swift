import Foundation

/// One problem found when validating model output, worded as zod 4 words it.
public struct ValidationIssue: Sendable, Hashable, CustomStringConvertible {
    /// Keys and array indices from the root, e.g. ["emotion", "intensity"] or ["speechActs", "0", "type"].
    public var path: [String]
    public var message: String

    public init(path: [String], message: String) {
        self.path = path
        self.message = message
    }

    /// "emotion.intensity: Too big: expected number to be <=3"; the root is "(root)".
    public var description: String {
        "\(path.isEmpty ? "(root)" : path.joined(separator: ".")): \(message)"
    }
}

/// Model output that did not match its schema.
public struct ValidationError: Error, LocalizedError, Sendable, Hashable {
    public var issues: [ValidationIssue]

    public init(issues: [ValidationIssue]) {
        self.issues = issues
    }

    /// The first five issues joined with "; ", as the pipeline's retry prompt quotes them.
    public var summary: String {
        issues.prefix(5).map(\.description).joined(separator: "; ")
    }

    public var errorDescription: String? { summary }
}

/// The subset of zod used by the model-output schemas.
public indirect enum ValidationShape: Sendable {
    case string(minLength: Int? = nil)
    /// `z.number()`, optionally `.int()`, `.min()`, `.max()`.
    case number(integer: Bool = false, min: Double? = nil, max: Double? = nil)
    case bool
    /// `z.enum([...])`.
    case oneOf([String])
    case array(ValidationShape)
    /// `z.object({...})` in schema order. Unknown keys are ignored (stripped).
    case object([Field])

    public struct Field: Sendable {
        public var name: String
        public var shape: ValidationShape
        /// `.optional()`: may be absent, but not null.
        public var optional: Bool

        public init(_ name: String, _ shape: ValidationShape, optional: Bool = false) {
            self.name = name
            self.shape = shape
            self.optional = optional
        }
    }

    public static func enumeration<E: RawRepresentable & CaseIterable>(_: E.Type) -> ValidationShape where E.RawValue == String {
        .oneOf(E.allCases.map(\.rawValue))
    }

    /// All issues for `value` (nil = absent), in schema order.
    public func issues(for value: JSONValue?, path: [String] = []) -> [ValidationIssue] {
        var out: [ValidationIssue] = []
        check(value, path, &out)
        return out
    }

    private static func received(_ v: JSONValue?) -> String {
        switch v {
        case nil: "undefined"
        case .null: "null"
        case .bool: "boolean"
        case .number: "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    private static func expected(_ type: String, _ v: JSONValue?) -> String {
        "Invalid input: expected \(type), received \(received(v))"
    }

    private static func fmt(_ d: Double) -> String { JSONText.number(d) }

    private func check(_ value: JSONValue?, _ path: [String], _ out: inout [ValidationIssue]) {
        func add(_ m: String) { out.append(ValidationIssue(path: path, message: m)) }
        switch self {
        case .string(let minLength):
            guard case .string(let s)? = value else { return add(Self.expected("string", value)) }
            if let minLength, s.unicodeScalars.count < minLength {
                add("Too small: expected string to have >=\(minLength) characters")
            }
        case .number(let integer, let min, let max):
            guard case .number(let n)? = value else { return add(Self.expected("number", value)) }
            if integer {
                guard n == n.rounded(.towardZero) else { return add("Invalid input: expected int, received number") }
                let safe = 9_007_199_254_740_991.0
                if n > safe { add("Too big: expected int to be <=\(Self.fmt(safe))") }
                if n < -safe { add("Too small: expected int to be >=\(Self.fmt(-safe))") }
            }
            if let min, n < min { add("Too small: expected number to be >=\(Self.fmt(min))") }
            if let max, n > max { add("Too big: expected number to be <=\(Self.fmt(max))") }
        case .bool:
            guard case .bool? = value else { return add(Self.expected("boolean", value)) }
        case .oneOf(let options):
            guard case .string(let s)? = value, options.contains(s) else {
                return add("Invalid option: expected one of \(options.map { "\"\($0)\"" }.joined(separator: "|"))")
            }
        case .array(let element):
            guard case .array(let items)? = value else { return add(Self.expected("array", value)) }
            for (i, item) in items.enumerated() { element.check(item, path + [String(i)], &out) }
        case .object(let fields):
            guard case .object(let obj)? = value else { return add(Self.expected("object", value)) }
            for f in fields {
                let v = obj[f.name]
                if f.optional && v == nil { continue }
                f.shape.check(v, path + [f.name], &out)
            }
        }
    }
}

/// A type decoded from model output after zod-equivalent validation: what zod accepts decodes
/// (unknown keys dropped, optional fields absent), what zod rejects throws `ValidationError`.
public protocol ModelOutput: Decodable, Sendable {
    static var validationShape: ValidationShape { get }
}

extension ModelOutput {
    /// Issues for a parsed JSON value; empty when valid.
    public static func issues(in value: JSONValue) -> [ValidationIssue] {
        validationShape.issues(for: value)
    }

    /// Validates and decodes a parsed JSON value.
    public static func validated(from value: JSONValue) throws(ValidationError) -> Self {
        let issues = issues(in: value)
        guard issues.isEmpty else { throw ValidationError(issues: issues) }
        do {
            // Re-serialize so numbers are canonical (2.0 -> 2) before Codable decoding.
            return try JSONDecoder().decode(Self.self, from: value.data())
        } catch {
            throw ValidationError(issues: [ValidationIssue(path: [], message: "Invalid input: \(error.localizedDescription)")])
        }
    }

    /// Parses and validates UTF-8 JSON text (e.g. `ReasoningProvider.generateJSON` output).
    /// Unparseable text throws a `ValidationError` with a single "(root)" issue.
    public static func validated(from data: Data) throws(ValidationError) -> Self {
        let value: JSONValue
        do {
            value = try JSONValue(parsing: data)
        } catch {
            throw ValidationError(issues: [ValidationIssue(path: [], message: "Invalid JSON: \(error.message)")])
        }
        return try validated(from: value)
    }
}

// MARK: - Shapes of the model-facing types (shared/src/index.ts, server/src/pipeline/schemas.ts)

extension SpeechAct {
    static let validationShape: ValidationShape = .object([
        .init("type", .enumeration(SpeechAct.Kind.self)),
        .init("content", .string()),
        .init("needsReply", .bool),
    ])
}

extension Intent.Emotion {
    static let validationShape: ValidationShape = .object([
        .init("primary", .string()),
        .init("intensity", .number(integer: true, min: 1, max: 3)),
        .init("evidence", .string()),
    ])
}

extension Intent.Stance {
    static let validationShape: ValidationShape = .object([
        .init("register", .enumeration(Register.self)),
        .init("directness", .enumeration(Intent.Directness.self)),
        .init("sincerity", .enumeration(Intent.Sincerity.self)),
    ])
}

extension Intent: ModelOutput {
    public static let validationShape: ValidationShape = .object([
        .init("sourceLang", .string(minLength: 2)),
        .init("transcript", .string()),
        .init("tokens", .array(.object([.init("surface", .string()), .init("romanization", .string()), .init("gloss", .string())]))),
        .init("gist", .string()),
        .init("speechActs", .array(SpeechAct.validationShape)),
        .init("emotion", Intent.Emotion.validationShape),
        .init("stance", Intent.Stance.validationShape),
        .init("implied", .array(.string())),
        .init("culturalNotes", .array(.string())),
        .init("mustPreserve", .array(.string())),
        .init("ambiguities", .array(.object([.init("span", .string()), .init("readings", .array(.string())), .init("chosen", .number(integer: true))]))),
        .init("literalTranslation", .string()),
        .init("speakerGender", .enumeration(SpeakerGender.self)),
        .init("suggestedTone", .enumeration(ToneID.self), optional: true),
        .init("confidence", .number(min: 0, max: 1)),
        .init("audioQualityNotes", .string(), optional: true),
    ])
}

extension IntentPatch: ModelOutput {
    public static let validationShape: ValidationShape = .object([
        .init("gist", .string(), optional: true),
        .init("speechActs", .array(SpeechAct.validationShape), optional: true),
        .init("emotion", Intent.Emotion.validationShape, optional: true),
        .init("stance", Intent.Stance.validationShape, optional: true),
        .init("implied", .array(.string()), optional: true),
        .init("mustPreserve", .array(.string()), optional: true),
    ])
}
