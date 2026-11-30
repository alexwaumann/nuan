import Foundation
import Vapor

/// What a device sends from Apple's App Attest and DeviceCheck. Optional in development mode.
public struct AttestationPayload: Codable, Sendable, Equatable {
    /// App Attest key id (`DCAppAttestService.generateKey`).
    public var keyId: String?
    /// App Attest attestation object for the registration challenge (`attestKey`), base64.
    public var attestationObject: Data?
    /// App Attest assertion for a session challenge (`generateAssertion`), base64.
    public var assertion: Data?
    /// DeviceCheck token (`DCDevice.generateToken`), base64.
    public var deviceCheckToken: Data?
}

/// Proof checked when a device registers.
public struct RegistrationEvidence: Sendable {
    public var nonce: Data
    public var signingKey: Data
    public var encryptionKey: Data
    public var attestation: AttestationPayload?
}

/// Proof checked when a device opens a session.
public struct SessionEvidence: Sendable {
    public var deviceID: UUID
    public var nonce: Data
    /// The App Attest key id stored at registration.
    public var attestKeyId: String?
    public var attestation: AttestationPayload?
}

/// The seam where Apple App Attest and DeviceCheck are enforced. The device's own P-256 signature is
/// always checked separately; this adds "the request comes from the genuine app on a real device".
public protocol DeviceIntegrity: Sendable {
    /// "development" or "appAttest", stored on the device row.
    var mode: String { get }
    /// Throws an `APIError` to refuse the registration. Returns the App Attest key id to store.
    func verifyRegistration(_ evidence: RegistrationEvidence) async throws -> String?
    /// Throws an `APIError` to refuse the session.
    func verifySession(_ evidence: SessionEvidence) async throws
}

/// Development mode: no Apple checks (the Simulator cannot do App Attest). Never use in production.
public struct DevelopmentIntegrity: DeviceIntegrity {
    public let mode = "development"
    public init() {}
    public func verifyRegistration(_ evidence: RegistrationEvidence) async throws -> String? { nil }
    public func verifySession(_ evidence: SessionEvidence) async throws {}
}

/// Production mode. Verifying App Attest attestations (certificate chain to Apple's App Attest root,
/// nonce = SHA256(authData || SHA256(challenge)), app id, counter) and assertions, and checking
/// DeviceCheck tokens with Apple's server API, are not implemented yet; until they are, this refuses
/// everything and `configure` refuses to start with it.
public struct AppAttestIntegrity: DeviceIntegrity {
    public let mode = "appAttest"
    public init() {}

    public func verifyRegistration(_ evidence: RegistrationEvidence) async throws -> String? {
        throw APIError(.forbidden, "attestation_failed", "Device attestation is required.")
    }

    public func verifySession(_ evidence: SessionEvidence) async throws {
        throw APIError(.forbidden, "attestation_failed", "Device attestation is required.")
    }
}
