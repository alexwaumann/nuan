import Foundation
import TranslatePipeline

/// Identifiers read from Info.plist (filled from build settings), so no prefix is hard-coded.
nonisolated enum AppConfig {
    /// "group.$(BUNDLE_PREFIX).nuan".
    static var appGroup: String? { value("NuanAppGroup") }

    /// "$(AppIdentifierPrefix)$(BUNDLE_PREFIX).nuan.shared". Nil when the build has no value; the
    /// Keychain then uses the first entry of `keychain-access-groups`, which is the same group.
    static var keychainGroup: String? { value("NuanKeychainGroup") }

    /// Nuan's server: `NUAN_SERVER_URL` from the build configuration (Base.xcconfig, overridden in
    /// Local.xcconfig), else http://localhost:8080.
    static var serverURL: URL { ServerConfiguration.url(from: Bundle.main.infoDictionary) }

    /// The prefix of the continued-processing task ids ("<bundle prefix>.nuan.pipeline"), from the
    /// wildcard in `BGTaskSchedulerPermittedIdentifiers`.
    static var backgroundTaskPrefix: String {
        let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        if let wildcard = ids.first(where: { $0.hasSuffix(".*") }) { return String(wildcard.dropLast(2)) }
        return (Bundle.main.bundleIdentifier ?? "nuan") + ".pipeline"
    }

    private static func value(_ key: String) -> String? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unexpanded build setting or an empty prefix ("…nuan.shared" without a team) is still usable;
        // only reject what clearly is not an identifier.
        if trimmed.isEmpty || trimmed.contains("$(") { return nil }
        return trimmed
    }
}

/// Launch arguments for UI tests and manual checks in the simulator.
///
/// - `-UseFakeProviders`: an in-process stand-in for Nuan's server with fake reasoning and speech
///   (no network), on the real App Group container, so everything else behaves as in production.
/// - `-ResetData`: deletes the database, media and the consent record before starting (fresh
///   install). The device keys stay, so the server still knows this device.
/// - `-FakeDelay <seconds>`: each fake model call takes this long (to watch the stage list).
/// - `-FakeSpeechFails`: fake speech always fails (audio error path).
/// - `-SeedHistory <n>`: adds n finished messages (paging checks).
/// - `-SkipOnboarding`: records consent so the tabs show at once.
/// - `-Tab new|history|people|settings`: the tab to open on.
nonisolated struct LaunchOptions: Sendable {
    var useFakeProviders = false
    var resetData = false
    var fakeDelay: Double?
    var fakeSpeechFails = false
    var seedHistory = 0
    var skipOnboarding = false
    var tab: AppTab?

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        useFakeProviders = arguments.contains("-UseFakeProviders")
        resetData = arguments.contains("-ResetData")
        fakeDelay = value(after: "-FakeDelay").flatMap(Double.init)
        fakeSpeechFails = arguments.contains("-FakeSpeechFails")
        seedHistory = value(after: "-SeedHistory").flatMap(Int.init) ?? 0
        skipOnboarding = arguments.contains("-SkipOnboarding")
        tab = value(after: "-Tab").flatMap(AppTab.init(rawValue:))
    }
}
