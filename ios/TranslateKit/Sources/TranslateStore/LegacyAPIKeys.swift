import Foundation
import Security

/// The Gemini and ElevenLabs keys earlier versions stored in the Keychain (when the owner brought
/// their own keys). Nuan no longer uses them: the app removes them once, at start.
public enum LegacyAPIKeys {
    /// (service, account) of each old item.
    static let items = [("Nuan.GeminiAPIKey", "gemini"), ("Nuan.ElevenLabsAPIKey", "elevenlabs")]

    /// Deletes the old items. Returns how many were there. Never throws (a Keychain without the
    /// entitlement, as in unsigned test hosts, simply has none).
    @discardableResult
    public static func removeAll(accessGroup: String?) -> Int {
        var removed = 0
        for (service, account) in items {
            var q: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecUseDataProtectionKeychain as String: true,
            ]
            if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
            if SecItemDelete(q as CFDictionary) == errSecSuccess { removed += 1 }
        }
        return removed
    }
}

/// Which consent the owner gave, kept as a small file in the shared container so the share
/// extension can tell whether the app was set up. A new `current` version asks everyone again
/// (version 2: messages go to Nuan's server instead of straight to Google with the owner's key).
public enum Consent {
    public static let current = 2

    private static func url(in paths: AppPaths) -> URL {
        paths.root.appending(path: "consent", directoryHint: .notDirectory)
    }

    /// The version agreed to, or nil.
    public static func version(in paths: AppPaths) -> Int? {
        guard let data = try? Data(contentsOf: url(in: paths)) else { return nil }
        return Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether the current consent was given.
    public static func isCurrent(in paths: AppPaths) -> Bool { (version(in: paths) ?? 0) >= current }

    /// Records agreement to the current version.
    public static func record(in paths: AppPaths) throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try Data(String(current).utf8).write(to: url(in: paths), options: .atomic)
    }

    /// Forgets it (tests, `-ResetData`).
    public static func clear(in paths: AppPaths) {
        try? FileManager.default.removeItem(at: url(in: paths))
    }
}
