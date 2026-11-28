import Foundation

/// Access to the shared test fixtures: `parity/` (golden files written by
/// ios/scripts/export-parity-fixtures.ts) and `media/` (sample audio and video).
public enum Fixtures {
    /// URL of a parity file, e.g. `parity("render-prompts")` or `parity("schemas/intent")`.
    public static func parity(_ name: String) -> URL {
        url("parity/\(name).json")
    }

    /// URL of a media sample, e.g. `media("thai-sample.wav")`.
    public static func media(_ fileName: String) -> URL {
        url("media/\(fileName)")
    }

    /// Decodes a parity file with the common envelope `{ fixture, generatedBy, notes, cases }`.
    public static func parityCases<Input: Decodable & Sendable, Expected: Decodable & Sendable>(
        _ name: String, input: Input.Type = Input.self, expected: Expected.Type = Expected.self
    ) throws -> ParityFile<Input, Expected> {
        try JSONDecoder().decode(ParityFile<Input, Expected>.self, from: Data(contentsOf: parity(name)))
    }

    private static func url(_ relativePath: String) -> URL {
        guard let root = Bundle.module.resourceURL else { fatalError("TranslateTestSupport has no resource bundle") }
        let url = root.appending(path: relativePath)
        precondition(FileManager.default.fileExists(atPath: url.path), "Missing fixture \(relativePath)")
        return url
    }
}

/// One golden file: named cases, each with its inputs and the expected output.
public struct ParityFile<Input: Decodable & Sendable, Expected: Decodable & Sendable>: Decodable, Sendable {
    public let fixture: String
    public let generatedBy: String
    public let notes: [String]
    public let cases: [ParityCase<Input, Expected>]
}

public struct ParityCase<Input: Decodable & Sendable, Expected: Decodable & Sendable>: Decodable, Sendable,
    CustomStringConvertible
{
    public let name: String
    public let input: Input
    public let expected: Expected
    /// The TypeScript output had a lone UTF-16 surrogate, replaced by U+FFFD in `expected`.
    public let loneSurrogateReplaced: Bool?

    /// Shown by Swift Testing for parameterized cases.
    public var description: String { name }
}

/// `{ system, prompt }` as returned by the TypeScript prompt builders.
public struct ExpectedPrompt: Decodable, Sendable, Equatable {
    public let system: String
    public let prompt: String
}
