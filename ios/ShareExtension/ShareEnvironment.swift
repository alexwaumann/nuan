import Foundation
import TranslateCore
import TranslateGemini
import TranslatePipeline
import TranslateStore

/// Builds the extension's object graph: always the shared App Group container and database (so a
/// message created here is in the app's History), with the Keychain key and Gemini, or with fake
/// providers when the fake-provider marker file is present (Debug builds only).
///
/// Fake-provider marker: a file named `UseFakeProviders` in `AppPaths.root`
/// (`<App Group>/Library/Application Support/Between/UseFakeProviders`). Extensions get no launch
/// arguments, so the app (launched with `-UseFakeProviders`) or a test script writes this file.
/// It may be empty; each non-empty line is an option:
///
/// - `delay=<seconds>`: every fake model call waits this long (to test dismissal mid-job).
/// - `offline`: every fake model call fails as if there were no connection.
/// - `fail`: understanding fails with a generic model error (to test Try again).
/// - `nokey`: behave as if no Gemini key were stored.
///
/// Like the app's `-UseFakeProviders` mode, the key check still reads the real Keychain (the app's
/// `-SkipOnboarding` stores a placeholder key there), so only the models are fake.
nonisolated enum ShareEnvironment {
    /// Info.plist key holding "group.$(BUNDLE_PREFIX).between".
    static let appGroupInfoKey = "BetweenAppGroup"
    /// Marker file name in `AppPaths.root`.
    static let fakeMarkerName = "UseFakeProviders"

    struct FakeOptions: Sendable, Equatable {
        var delay: Duration?
        var offline = false
        var fail = false
        var noKey = false

        init(contents: String) {
            for raw in contents.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
                if line.hasPrefix("delay="), let s = Double(line.dropFirst("delay=".count)), s > 0 {
                    delay = .milliseconds(Int(s * 1000))
                } else if line == "offline" {
                    offline = true
                } else if line == "fail" {
                    fail = true
                } else if line == "nokey" {
                    noKey = true
                }
            }
        }
    }

    enum SetupError: Error {
        case noAppGroup
    }

    /// The App Group id from Info.plist.
    static var appGroup: String? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: appGroupInfoKey) as? String,
            !id.isEmpty, !id.contains("$(")
        else { return nil }
        return id
    }

    /// The environment for this extension process (role `.shareExtension`).
    static func make() throws -> AppEnvironment {
        guard let group = appGroup, let paths = try? AppPaths.appGroup(group) else { throw SetupError.noAppGroup }
        try paths.prepare()
        if let fake = fakeOptions(paths: paths) {
            return try makeFake(paths: paths, group: group, options: fake)
        }
        // The keys are only read here, so no access group is needed: a query without one searches
        // every group the extension is entitled to, including the shared one the app writes to.
        // Speech follows the voice service chosen in the app's Settings (Gemini or ElevenLabs); the
        // ElevenLabs key is read only when ElevenLabs is chosen and audio is requested.
        return try AppEnvironment.production(appGroup: group, keychainAccessGroup: nil, role: .shareExtension)
    }

    /// The marker's options, or nil when the marker is absent (or in Release builds).
    static func fakeOptions(paths: AppPaths) -> FakeOptions? {
        #if DEBUG
        let marker = paths.root.appending(path: fakeMarkerName, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return nil }
        return FakeOptions(contents: (try? String(contentsOf: marker, encoding: .utf8)) ?? "")
        #else
        return nil
        #endif
    }

    /// Fake providers on the real shared database (with the Darwin ping, so the app's History
    /// updates live) and the real Keychain, like the app's `-UseFakeProviders` mode.
    private static func makeFake(paths: AppPaths, group: String, options: FakeOptions) throws -> AppEnvironment {
        let database = try AppDatabase.open(paths: paths, darwinName: AppDatabase.darwinName(forGroup: group))
        let reasoning = FakeReasoning(delay: options.delay)
        let speech = FakeSpeech(
            failure: options.offline ? ProviderError(GeminiMessages.offline, retryable: true) : nil, delay: options.delay)
        if options.offline {
            for label in ["understand", "render"] {
                for _ in 0..<20 { reasoning.script(label, .fail(ProviderError(GeminiMessages.offline, retryable: true))) }
            }
        } else if options.fail {
            reasoning.script("understand", .fail(ProviderError("The model is overloaded right now. Please try again.")))
        }
        return AppEnvironment(
            role: .shareExtension, paths: paths, database: database,
            keyStore: options.noKey ? InMemoryKeyStore(key: nil) : KeychainStore(accessGroup: nil), reasoning: reasoning,
            speech: speech, keyValidator: FakeKeyValidator(),
            elevenLabsKeyStore: KeychainStore.elevenLabs(accessGroup: nil), elevenLabsSpeech: speech,
            elevenLabs: FakeElevenLabsService(), usesFakeProviders: true)
    }
}
