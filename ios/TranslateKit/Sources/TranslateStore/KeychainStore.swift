import Foundation
import Security
import Synchronization

/// Where an API key lives (the Gemini key, and the optional ElevenLabs key). Implementations never log the key.
public protocol APIKeyStore: Sendable {
    /// The stored key, or nil.
    func readKey() throws -> String?
    /// Stores (or replaces) the key. Leading/trailing whitespace is removed; an empty key throws.
    func saveKey(_ key: String) throws
    /// Removes the key; no error when there is none.
    func deleteKey() throws
}

extension APIKeyStore {
    /// Whether a key is stored.
    public func hasKey() throws -> Bool { try readKey() != nil }
}

/// Helpers for showing a key without revealing it.
public enum APIKeyDisplay {
    /// The last four characters ("abcd" for "...abcd"); the whole key when shorter.
    public static func last4(_ key: String) -> String { String(key.suffix(4)) }

    /// "Key ending in ....abcd" (Settings).
    public static func endingIn(_ key: String) -> String { "Key ending in ....\(last4(key))" }
}

public struct KeychainError: Error, LocalizedError, Sendable, Equatable {
    public var status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    /// The process has no keychain entitlement (e.g. an unsigned test host).
    public var isMissingEntitlement: Bool { status == errSecMissingEntitlement }

    public var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "OSStatus \(status)"
        return "Keychain error: \(text)"
    }
}

/// An API key as a generic password (Gemini by default, see `elevenLabs(accessGroup:)`): `kSecAttrAccessibleAfterFirstUnlock`, not synchronizable,
/// in the shared access group so the share extension can read it.
public struct KeychainStore: APIKeyStore {
    public static let defaultService = "Between.GeminiAPIKey"
    public static let defaultAccount = "gemini"
    public static let elevenLabsService = "Between.ElevenLabsAPIKey"
    public static let elevenLabsAccount = "elevenlabs"

    /// The ElevenLabs key: a second item in the same shared access group (the share extension reads it).
    public static func elevenLabs(accessGroup: String?) -> KeychainStore {
        KeychainStore(service: elevenLabsService, account: elevenLabsAccount, accessGroup: accessGroup)
    }

    public let service: String
    public let account: String
    /// "$(AppIdentifierPrefix)$(BUNDLE_PREFIX).between.shared" in the app and extension; nil uses
    /// the process's default group.
    public let accessGroup: String?

    public init(service: String = KeychainStore.defaultService, account: String = KeychainStore.defaultAccount, accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    private var baseQuery: [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func readKey() throws -> String? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            guard let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    public func saveKey(_ key: String) throws {
        let data = Data(try normalizedKey(key).utf8)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            for (k, v) in attrs { add[k] = v }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func deleteKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// In-memory key store for tests and previews.
public final class InMemoryKeyStore: APIKeyStore {
    private let key: Mutex<String?>

    public init(key: String? = nil) {
        self.key = Mutex(key)
    }

    public func readKey() throws -> String? { key.withLock { $0 } }
    public func saveKey(_ key: String) throws {
        let k = try normalizedKey(key)
        self.key.withLock { $0 = k }
    }
    public func deleteKey() throws { key.withLock { $0 = nil } }
}

/// Error for an empty key.
public struct EmptyAPIKeyError: Error, LocalizedError, Sendable, Equatable {
    public init() {}
    public var errorDescription: String? { "The API key is empty." }
}

func normalizedKey(_ key: String) throws -> String {
    let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !k.isEmpty else { throw EmptyAPIKeyError() }
    return k
}
