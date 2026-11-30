import Crypto
import Foundation

/// The signature and encryption schemes of the client contract (see API.md).
public enum DeviceCrypto {
    /// HPKE (RFC 9180) base mode, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM.
    public static let ciphersuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    /// HPKE `info` for job results.
    public static let resultInfo = Data("nuan result v1".utf8)

    /// The bytes a device signs to register.
    public static func registrationMessage(nonce: Data, signingKey: Data, encryptionKey: Data) -> Data {
        Data(
            "nuan-register-v1\n\(nonce.base64EncodedString())\n\(signingKey.base64EncodedString())\n\(encryptionKey.base64EncodedString())"
                .utf8)
    }

    /// The bytes a device signs to open a session.
    public static func sessionMessage(nonce: Data, deviceID: UUID) -> Data {
        Data("nuan-session-v1\n\(nonce.base64EncodedString())\n\(deviceID.uuidString.lowercased())".utf8)
    }

    /// The additional authenticated data of a job result: the job id the device chose.
    public static func resultAAD(clientJobID: String) -> Data {
        Data("nuan-job:\(clientJobID)".utf8)
    }

    /// Whether `key` (X9.63) is a valid P-256 public key.
    public static func isValidPublicKey(_ key: Data) -> Bool {
        key.count == 65 && (try? P256.Signing.PublicKey(x963Representation: key)) != nil
    }

    /// Verifies an ECDSA P-256 / SHA-256 signature, raw (r || s, 64 bytes) or DER.
    public static func verify(signature: Data, of message: Data, by key: Data) -> Bool {
        guard let publicKey = try? P256.Signing.PublicKey(x963Representation: key) else { return false }
        let sig: P256.Signing.ECDSASignature?
        if signature.count == 64 {
            sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
        } else {
            sig = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        }
        guard let sig else { return false }
        return publicKey.isValidSignature(sig, for: message)
    }

    /// Encrypts a result to the device's key agreement key. Returns the encapsulated key and the
    /// ciphertext (AES-GCM, tag appended).
    public static func seal(_ plaintext: Data, to encryptionKey: Data, clientJobID: String) throws -> (encapsulatedKey: Data, ciphertext: Data) {
        let recipient = try P256.KeyAgreement.PublicKey(x963Representation: encryptionKey)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: ciphersuite, info: resultInfo)
        let ciphertext = try sender.seal(plaintext, authenticating: resultAAD(clientJobID: clientJobID))
        return (sender.encapsulatedKey, ciphertext)
    }

    /// The device side of `seal` (used by tests; the app does the same with CryptoKit).
    public static func open(
        encapsulatedKey: Data, ciphertext: Data, with privateKey: P256.KeyAgreement.PrivateKey, clientJobID: String
    ) throws -> Data {
        var recipient = try HPKE.Recipient(
            privateKey: privateKey, ciphersuite: ciphersuite, info: resultInfo, encapsulatedKey: encapsulatedKey)
        return try recipient.open(ciphertext, authenticating: resultAAD(clientJobID: clientJobID))
    }

    /// 32 random bytes.
    public static func randomBytes(_ count: Int = 32) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }

    /// Lowercase hex SHA-256.
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
