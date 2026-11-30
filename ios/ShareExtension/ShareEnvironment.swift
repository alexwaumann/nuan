import Foundation
import TranslateCore
import TranslatePipeline
import TranslateStore

/// Builds the extension's object graph: always the shared App Group container and database (so a
/// message created here is in the app's History), with the device keys shared with the app and
/// Nuan's server, or with an in-process server and fake providers when the fake-provider marker
/// file is present (Debug builds only).
///
/// Fake-provider marker: a file named `UseFakeProviders` in `AppPaths.root`
/// (`<App Group>/Library/Application Support/Nuan/UseFakeProviders`). Extensions get no launch
/// arguments, so the app (launched with `-UseFakeProviders`) or a test script writes this file.
/// It may be empty; each non-empty line is an option:
///
/// - `delay=<seconds>`: every fake model call waits this long (to test dismissal mid-job).
/// - `offline`: the server can't be reached.
/// - `fail`: understanding fails with a generic model error (to test Try again).
///
/// Like the app's `-UseFakeProviders` mode, the consent check reads the real container (the app's
/// `-SkipOnboarding` records it), so only the server is fake.
nonisolated enum ShareEnvironment {
    /// Info.plist key holding "group.$(BUNDLE_PREFIX).nuan".
    static let appGroupInfoKey = "NuanAppGroup"
    /// Marker file name in `AppPaths.root`.
    static let fakeMarkerName = "UseFakeProviders"

    struct FakeOptions: Sendable, Equatable {
        var delay: Duration?
        var offline = false
        var fail = false

        init(contents: String) {
            for raw in contents.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
                if line.hasPrefix("delay="), let s = Double(line.dropFirst("delay=".count)), s > 0 {
                    delay = .milliseconds(Int(s * 1000))
                } else if line == "offline" {
                    offline = true
                } else if line == "fail" {
                    fail = true
                }
            }
        }
    }

    enum SetupError: Error {
        case noAppGroup
    }

    /// The App Group id from Info.plist.
    static var appGroup: String? { infoValue(appGroupInfoKey) }

    /// The Keychain group shared with the app, from Info.plist. Nil: the extension's default
    /// group, which is the same one.
    static var keychainGroup: String? { infoValue("NuanKeychainGroup") }

    private static func infoValue(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
            !value.isEmpty, !value.contains("$(")
        else { return nil }
        return value
    }

    /// The environment for this extension process (role `.shareExtension`).
    static func make() throws -> AppEnvironment {
        guard let group = appGroup, let paths = try? AppPaths.appGroup(group) else { throw SetupError.noAppGroup }
        try paths.prepare()
        if let fake = fakeOptions(paths: paths) {
            return try makeFake(paths: paths, group: group, options: fake)
        }
        // The device keys live in the Keychain group shared with the app, so the extension is the
        // same device to the server. Speech uses the voice chosen in the app's Settings.
        return try AppEnvironment.production(
            appGroup: group, keychainAccessGroup: keychainGroup,
            serverURL: ServerConfiguration.url(from: Bundle.main.infoDictionary), role: .shareExtension)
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

    /// An in-process server with fake providers on the real shared database (with the Darwin ping,
    /// so the app's History updates live), like the app's `-UseFakeProviders` mode.
    private static func makeFake(paths: AppPaths, group: String, options: FakeOptions) throws -> AppEnvironment {
        let database = try AppDatabase.open(paths: paths, darwinName: AppDatabase.darwinName(forGroup: group))
        let reasoning = FakeReasoning(delay: options.delay)
        let speech = FakeSpeech(delay: options.delay)
        if options.fail {
            reasoning.script("understand", .fail(ProviderError("The model is overloaded right now. Please try again.")))
        }
        let service = LocalNuanService(reasoning: reasoning, speech: speech, elevenLabsSpeech: speech)
        service.unreachable = options.offline
        return AppEnvironment(
            role: .shareExtension, paths: paths, database: database, service: service, usesFakeProviders: true)
    }
}
