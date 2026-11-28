import Foundation
import TranslateGemini

/// Identifiers read from Info.plist (filled from build settings), so no prefix is hard-coded.
nonisolated enum AppConfig {
    /// "group.$(BUNDLE_PREFIX).between".
    static var appGroup: String? { value("BetweenAppGroup") }

    /// "$(AppIdentifierPrefix)$(BUNDLE_PREFIX).between.shared". Nil when the build has no value; the
    /// Keychain then uses the first entry of `keychain-access-groups`, which is the same group.
    static var keychainGroup: String? { value("BetweenKeychainGroup") }

    /// The prefix of the continued-processing task ids ("<bundle prefix>.between.pipeline"), from the
    /// wildcard in `BGTaskSchedulerPermittedIdentifiers`.
    static var backgroundTaskPrefix: String {
        let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        if let wildcard = ids.first(where: { $0.hasSuffix(".*") }) { return String(wildcard.dropLast(2)) }
        return (Bundle.main.bundleIdentifier ?? "between") + ".pipeline"
    }

    private static func value(_ key: String) -> String? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unexpanded build setting or an empty prefix ("…between.shared" without a team) is still usable;
        // only reject what clearly is not an identifier.
        if trimmed.isEmpty || trimmed.contains("$(") { return nil }
        return trimmed
    }
}

/// Launch arguments for UI tests and manual checks in the simulator.
///
/// - `-UseFakeProviders`: fake reasoning and speech (no network), the real App Group container and
///   the real Keychain, so everything else behaves as in production.
/// - `-ResetData`: deletes the database, media and the stored key before starting (fresh install).
/// - `-FakeDelay <seconds>`: each fake model call takes this long (to watch the stage list).
/// - `-FakeKeyValidation valid|offline|invalid|rateLimited|apiNotEnabled`: what checking a key answers.
/// - `-FakeSpeechFails`: fake speech always fails (audio error path).
/// - `-RealElevenLabsSpeech`: with `-UseFakeProviders`, ElevenLabs speech, voices and account are
///   real (the ElevenLabs key from Settings is used); reasoning and Gemini speech stay fake.
/// - `-SeedHistory <n>`: adds n finished messages (paging checks).
/// - `-SkipOnboarding`: stores a fake key so the tabs show at once.
/// - `-Tab new|history|people|settings`: the tab to open on.
nonisolated struct LaunchOptions: Sendable {
    var useFakeProviders = false
    var resetData = false
    var fakeDelay: Double?
    var fakeKeyValidation: KeyValidationResult = .valid
    var fakeSpeechFails = false
    var realElevenLabsSpeech = false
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
        realElevenLabsSpeech = arguments.contains("-RealElevenLabsSpeech")
        seedHistory = value(after: "-SeedHistory").flatMap(Int.init) ?? 0
        skipOnboarding = arguments.contains("-SkipOnboarding")
        tab = value(after: "-Tab").flatMap(AppTab.init(rawValue:))
        switch value(after: "-FakeKeyValidation") {
        case "offline": fakeKeyValidation = .offline
        case "invalid": fakeKeyValidation = .invalidKey
        case "rateLimited": fakeKeyValidation = .rateLimited
        case "apiNotEnabled": fakeKeyValidation = .apiNotEnabled
        default: fakeKeyValidation = .valid
        }
    }
}
