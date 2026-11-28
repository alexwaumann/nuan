import Foundation
import Testing
import TranslateCore
import TranslateTestSupport

/// WP0 smoke tests: the module builds, its schema resources ship, and they match the parity copies.
@Suite struct ScaffoldTests {
    @Test(arguments: ["intent", "render", "back-translation", "drift"])
    func schemaResourceMatchesParityFixture(name: String) throws {
        let shipped = try #require(TranslateCoreModule.schemaURL(name))
        #expect(try Data(contentsOf: shipped) == Data(contentsOf: Fixtures.parity("schemas/\(name)")))
    }

    @Test func parityFilesDecode() throws {
        let tts = try Fixtures.parityCases("tts-style", input: [String: String].self, expected: String.self)
        #expect(tts.cases.count == 32)
        let prompts = try Fixtures.parityCases("back-translation-prompts", input: AnyInput.self, expected: ExpectedPrompt.self)
        #expect(!prompts.cases.isEmpty)
    }
}

/// Ignores the input; enough to check that the envelope decodes.
private struct AnyInput: Decodable, Sendable {
    init(from decoder: any Decoder) throws {}
}
