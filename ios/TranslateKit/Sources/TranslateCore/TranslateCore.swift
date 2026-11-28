import Foundation

// TranslateCore: models, validation, languages, tones, voices, defaults, prompts, schemas, provider
// protocols and pure UI helpers. Foundation only; every public type is Sendable. See ios/PLAN.md.

public enum TranslateCoreModule {
    public static let name = "TranslateCore"

    /// URL of a shipped model schema resource by file name ("intent", "render", "back-translation",
    /// "drift"). Prefer `ModelSchema`.
    public static func schemaURL(_ name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Schemas")
    }
}
