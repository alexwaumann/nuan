import Crypto
import Fluent
import Foundation
import Vapor

struct ChallengeResponse: Content {
    var challengeId: UUID
    /// 32 random bytes, base64.
    var nonce: Data
    var expiresAt: Date
}

struct RegisterRequest: Content {
    /// X9.63 uncompressed P-256 ECDSA public key (65 bytes), base64.
    var signingKey: Data
    /// X9.63 uncompressed P-256 key agreement public key (65 bytes), base64.
    var encryptionKey: Data
    var challengeId: UUID
    /// ECDSA P-256 SHA-256 signature of the registration message, raw r||s (64 bytes) or DER, base64.
    var signature: Data
    var attestation: AttestationPayload?
}

struct RegisterResponse: Content {
    var deviceId: UUID
    var plan: String
}

struct SessionRequest: Content {
    var deviceId: UUID
    var challengeId: UUID
    var signature: Data
    var attestation: AttestationPayload?
}

struct SessionResponse: Content {
    /// Send as `Authorization: Bearer <token>`.
    var token: String
    var expiresAt: Date
}

struct AuthenticatedDeviceKey: StorageKey {
    typealias Value = DeviceRecord
}

extension Request {
    /// The device of a request that passed `DeviceAuthMiddleware`.
    var device: DeviceRecord {
        get throws {
            guard let d = storage[AuthenticatedDeviceKey.self] else { throw APIError.unauthorized }
            return d
        }
    }

    var deviceID: UUID {
        get throws {
            guard let id = try device.id else { throw APIError.unauthorized }
            return id
        }
    }

    /// The client's address (the first X-Forwarded-For entry when NUAN_TRUST_PROXY=1).
    var clientIP: String {
        if Environment.get("NUAN_TRUST_PROXY") == "1",
            let forwarded = headers.first(name: "X-Forwarded-For")?.split(separator: ",").first
        {
            return forwarded.trimmingCharacters(in: .whitespaces)
        }
        return remoteAddress?.ipAddress ?? "unknown"
    }
}

enum AuthController {
    static func challenge(_ req: Request) async throws -> ChallengeResponse {
        let nuan = req.nuan
        let now = nuan.clock()
        if let wait = await nuan.limiter.hit(
            "challenge:\(req.clientIP)", limit: nuan.config.limits.challengesPerMinutePerIP, per: 60, now: now)
        {
            throw APIError.rateLimited(retryAfter: wait)
        }
        let record = ChallengeRecord(nonce: DeviceCrypto.randomBytes(), expiresAt: now.addingTimeInterval(nuan.config.challengeTTLSeconds))
        try await record.create(on: req.db)
        return ChallengeResponse(challengeId: try record.requireID(), nonce: record.nonce, expiresAt: record.expiresAt)
    }

    /// Takes the challenge (single use) and returns its nonce.
    static func consumeChallenge(_ id: UUID, on db: any Database, now: Date) async throws -> Data {
        guard let record = try await ChallengeRecord.find(id, on: db) else {
            throw APIError(.unauthorized, "challenge_invalid", "Unknown or used challenge. Ask for a new one.")
        }
        try await record.delete(on: db)
        guard record.expiresAt > now else {
            throw APIError(.unauthorized, "challenge_invalid", "The challenge expired. Ask for a new one.")
        }
        return record.nonce
    }

    static func register(_ req: Request) async throws -> Response {
        let nuan = req.nuan
        let now = nuan.clock()
        if let wait = await nuan.limiter.hit(
            "register:\(req.clientIP)", limit: nuan.config.limits.registrationsPerHourPerIP, per: 3600, now: now)
        {
            throw APIError.rateLimited(retryAfter: wait)
        }
        let body = try req.content.decode(RegisterRequest.self)
        guard DeviceCrypto.isValidPublicKey(body.signingKey) else { throw APIError.invalid("signingKey is not a P-256 public key (X9.63, 65 bytes).") }
        guard body.encryptionKey.count == 65, (try? P256.KeyAgreement.PublicKey(x963Representation: body.encryptionKey)) != nil else {
            throw APIError.invalid("encryptionKey is not a P-256 public key (X9.63, 65 bytes).")
        }
        let nonce = try await consumeChallenge(body.challengeId, on: req.db, now: now)
        let message = DeviceCrypto.registrationMessage(nonce: nonce, signingKey: body.signingKey, encryptionKey: body.encryptionKey)
        guard DeviceCrypto.verify(signature: body.signature, of: message, by: body.signingKey) else {
            throw APIError(.unauthorized, "signature_invalid", "The signature does not match.")
        }
        let attestKeyId = try await nuan.integrity.verifyRegistration(
            RegistrationEvidence(nonce: nonce, signingKey: body.signingKey, encryptionKey: body.encryptionKey, attestation: body.attestation))

        // Registering the same key again returns the same device.
        if let existing = try await DeviceRecord.query(on: req.db).filter(\.$signingKey == body.signingKey).first() {
            if existing.encryptionKey != body.encryptionKey {
                throw APIError(.conflict, "device_exists", "This signing key is already registered with another encryption key.")
            }
            let response = Response(status: .ok)
            try response.content.encode(RegisterResponse(deviceId: try existing.requireID(), plan: existing.plan))
            return response
        }
        let device = DeviceRecord(
            signingKey: body.signingKey, encryptionKey: body.encryptionKey, plan: .standard, attestation: nuan.integrity.mode,
            createdAt: now)
        device.attestKeyId = attestKeyId
        try await device.create(on: req.db)
        nuan.log.log(.info, .deviceRegistered, [.device: .id(try device.requireID()), .attestation: .code(device.attestation)])
        let response = Response(status: .created)
        try response.content.encode(RegisterResponse(deviceId: try device.requireID(), plan: device.plan))
        return response
    }

    static func session(_ req: Request) async throws -> SessionResponse {
        let nuan = req.nuan
        let now = nuan.clock()
        let body = try req.content.decode(SessionRequest.self)
        if let wait = await nuan.limiter.hit(
            "session:\(body.deviceId)", limit: nuan.config.limits.challengesPerMinutePerIP, per: 60, now: now)
        {
            throw APIError.rateLimited(retryAfter: wait)
        }
        let nonce = try await consumeChallenge(body.challengeId, on: req.db, now: now)
        guard let device = try await DeviceRecord.find(body.deviceId, on: req.db) else {
            throw APIError(.unauthorized, "unknown_device", "This device is not registered.")
        }
        let message = DeviceCrypto.sessionMessage(nonce: nonce, deviceID: body.deviceId)
        guard DeviceCrypto.verify(signature: body.signature, of: message, by: device.signingKey) else {
            throw APIError(.unauthorized, "signature_invalid", "The signature does not match.")
        }
        try await nuan.integrity.verifySession(
            SessionEvidence(deviceID: body.deviceId, nonce: nonce, attestKeyId: device.attestKeyId, attestation: body.attestation))
        let token = DeviceCrypto.randomBytes().base64URLEncoded
        let expires = now.addingTimeInterval(nuan.config.sessionTTLMinutes * 60)
        try await DeviceSessionRecord(tokenHash: DeviceCrypto.sha256Hex(Data(token.utf8)), deviceID: body.deviceId, expiresAt: expires)
            .create(on: req.db)
        nuan.log.log(.info, .sessionCreated, [.device: .id(body.deviceId)])
        return SessionResponse(token: token, expiresAt: expires)
    }
}

/// Requires `Authorization: Bearer <token>` from `POST /v1/sessions`; applies the per-device
/// request rate limit.
struct DeviceAuthMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard let token = request.headers.bearerAuthorization?.token, !token.isEmpty else { throw APIError.unauthorized }
        let nuan = request.nuan
        let now = nuan.clock()
        guard
            let session = try await DeviceSessionRecord.query(on: request.db)
                .filter(\.$tokenHash == DeviceCrypto.sha256Hex(Data(token.utf8)))
                .filter(\.$expiresAt > now)
                .first(),
            let device = try await DeviceRecord.find(session.deviceID, on: request.db)
        else { throw APIError.unauthorized }
        if let wait = await nuan.limiter.hit(
            "requests:\(session.deviceID)", limit: nuan.config.limits.requestsPerMinute, per: 60, now: now)
        {
            nuan.log.log(.notice, .rateLimited, [.device: .id(session.deviceID), .code: .code("requests")])
            throw APIError.rateLimited(retryAfter: wait)
        }
        if (device.lastSeenAt.map { now.timeIntervalSince($0) > 3600 }) ?? true {
            device.lastSeenAt = now
            try await device.save(on: request.db)
        }
        request.storage[AuthenticatedDeviceKey.self] = device
        return try await next.respond(to: request)
    }
}

extension Data {
    /// Base64url without padding.
    var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
