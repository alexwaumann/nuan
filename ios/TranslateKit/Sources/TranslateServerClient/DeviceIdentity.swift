import CryptoKit
import Foundation
import Security
import Synchronization

/// This install's two P-256 keys (API.md "Device identity") and the device id the server gave it.
/// The signing key proves it is this device; the key agreement key opens job results.
public struct DeviceIdentity: Sendable {
    public let signingKey: P256.Signing.PrivateKey
    public let encryptionKey: P256.KeyAgreement.PrivateKey
    /// Set once registered (upper or lower case, as the server wrote it).
    public var deviceId: String?

    public init(signingKey: P256.Signing.PrivateKey, encryptionKey: P256.KeyAgreement.PrivateKey, deviceId: String? = nil) {
        self.signingKey = signingKey
        self.encryptionKey = encryptionKey
        self.deviceId = deviceId
    }

    /// Two new keys, not registered.
    public static func generate() -> DeviceIdentity {
        DeviceIdentity(signingKey: P256.Signing.PrivateKey(), encryptionKey: P256.KeyAgreement.PrivateKey())
    }

    /// X9.63 uncompressed public keys (65 bytes each).
    public var signingPublicKey: Data { signingKey.publicKey.x963Representation }
    public var encryptionPublicKey: Data { encryptionKey.publicKey.x963Representation }

    /// The stored form: raw private keys and the device id.
    struct Stored: Codable {
        var signing: Data
        var encryption: Data
        var deviceId: String?
    }

    var stored: Stored {
        Stored(signing: signingKey.rawRepresentation, encryption: encryptionKey.rawRepresentation, deviceId: deviceId)
    }

    init(_ s: Stored) throws {
        signingKey = try P256.Signing.PrivateKey(rawRepresentation: s.signing)
        encryptionKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: s.encryption)
        deviceId = s.deviceId
    }
}

/// Where the device identity lives. Shared by the app and its share extension, so both are the
/// same device to the server.
public protocol DeviceIdentityStore: Sendable {
    /// The stored identity, or nil.
    func load() throws -> DeviceIdentity?
    /// Stores `identity` unless one is already stored, and returns the stored one (so two
    /// processes creating keys at the same moment end up with the same keys).
    func insertIfAbsent(_ identity: DeviceIdentity) throws -> DeviceIdentity
    /// Records the device id for the stored keys.
    func setDeviceId(_ id: String?) throws
    /// Removes the identity; no error when there is none.
    func delete() throws
}

extension DeviceIdentityStore {
    /// The stored identity, or new keys stored now.
    public func loadOrCreate() throws -> DeviceIdentity {
        if let existing = try load() { return existing }
        return try insertIfAbsent(.generate())
    }
}

public struct DeviceKeychainError: Error, LocalizedError, Sendable, Equatable {
    public var status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var isMissingEntitlement: Bool { status == errSecMissingEntitlement }

    public var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "OSStatus \(status)"
        return "Nuan couldn't read this iPhone's sign-in keys (Keychain: \(text))."
    }
}

/// The identity as one generic-password item: in the access group shared with the share
/// extension, available after first unlock, this device only, never synchronized to iCloud
/// Keychain (and not moved to a new phone by a backup: a new phone is a new device).
public struct KeychainDeviceIdentityStore: DeviceIdentityStore {
    public static let defaultService = "Nuan.DeviceIdentity"
    public static let account = "device"

    public let service: String
    /// "$(AppIdentifierPrefix)$(BUNDLE_PREFIX).nuan.shared"; nil uses the process's default group
    /// (for reads, every group the process is entitled to).
    public let accessGroup: String?

    public init(service: String = KeychainDeviceIdentityStore.defaultService, accessGroup: String?) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private var baseQuery: [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.account,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func load() throws -> DeviceIdentity? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            guard let data = out as? Data else { return nil }
            return try DeviceIdentity(JSONDecoder().decode(DeviceIdentity.Stored.self, from: data))
        case errSecItemNotFound:
            return nil
        default:
            throw DeviceKeychainError(status: status)
        }
    }

    public func insertIfAbsent(_ identity: DeviceIdentity) throws -> DeviceIdentity {
        var add = baseQuery
        add[kSecValueData as String] = try JSONEncoder().encode(identity.stored)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return identity
        case errSecDuplicateItem:
            guard let existing = try load() else { throw DeviceKeychainError(status: status) }
            return existing
        default:
            throw DeviceKeychainError(status: status)
        }
    }

    public func setDeviceId(_ id: String?) throws {
        guard var identity = try load() else { return }
        identity.deviceId = id
        let attrs: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(identity.stored)]
        let status = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        guard status == errSecSuccess else { throw DeviceKeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw DeviceKeychainError(status: status) }
    }
}

/// In memory: tests, previews and the fake-provider mode.
public final class InMemoryDeviceIdentityStore: DeviceIdentityStore {
    private let identity: Mutex<DeviceIdentity?>

    public init(_ identity: DeviceIdentity? = nil) {
        self.identity = Mutex(identity)
    }

    public func load() throws -> DeviceIdentity? { identity.withLock { $0 } }

    public func insertIfAbsent(_ new: DeviceIdentity) throws -> DeviceIdentity {
        identity.withLock { current in
            if let current { return current }
            current = new
            return new
        }
    }

    public func setDeviceId(_ id: String?) throws {
        identity.withLock { $0?.deviceId = id }
    }

    public func delete() throws { identity.withLock { $0 = nil } }
}

/// The signature and result encryption of the contract.
public enum DeviceCrypto {
    public static let resultInfo = Data("nuan result v1".utf8)

    public static func registrationMessage(nonce: Data, signingKey: Data, encryptionKey: Data) -> Data {
        Data(
            "nuan-register-v1\n\(nonce.base64EncodedString())\n\(signingKey.base64EncodedString())\n\(encryptionKey.base64EncodedString())"
                .utf8)
    }

    public static func sessionMessage(nonce: Data, deviceId: String) -> Data {
        Data("nuan-session-v1\n\(nonce.base64EncodedString())\n\(deviceId.lowercased())".utf8)
    }

    /// `nuan-job:` + the job id exactly as the server returned it.
    public static func resultAAD(jobId: String) -> Data { Data("nuan-job:\(jobId)".utf8) }

    /// Opens a sealed result (HPKE base mode, P-256 / HKDF-SHA256 / AES-256-GCM).
    public static func open(_ sealed: JobView.SealedResult, jobId: String, with key: P256.KeyAgreement.PrivateKey) throws -> Data {
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256, info: resultInfo, encapsulatedKey: sealed.encapsulatedKey)
        return try recipient.open(sealed.ciphertext, authenticating: resultAAD(jobId: jobId))
    }

    /// The server's side of `open` (tests and the stub server).
    public static func seal(_ plaintext: Data, to key: P256.KeyAgreement.PublicKey, jobId: String) throws -> JobView.SealedResult {
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: .P256_SHA256_AES_GCM_256, info: resultInfo)
        let ciphertext = try sender.seal(plaintext, authenticating: resultAAD(jobId: jobId))
        return JobView.SealedResult(encapsulatedKey: sender.encapsulatedKey, ciphertext: ciphertext)
    }
}

/// Where App Attest and DeviceCheck evidence will come from. Today nothing is attested (the
/// server runs in development mode and the Simulator cannot attest).
public protocol DeviceAttesting: Sendable {
    /// Evidence for registration, bound to the challenge nonce. Nil: none.
    func registrationEvidence(nonce: Data) async -> AttestationPayload?
    /// Evidence for a session, bound to the session nonce. Nil: none.
    func sessionEvidence(nonce: Data) async -> AttestationPayload?
}

/// Sends no attestation.
public struct NoAttestation: DeviceAttesting {
    public init() {}
    public func registrationEvidence(nonce: Data) async -> AttestationPayload? { nil }
    public func sessionEvidence(nonce: Data) async -> AttestationPayload? { nil }
}
