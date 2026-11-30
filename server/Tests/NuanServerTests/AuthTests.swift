import Crypto
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import NuanServer

@Suite struct AuthTests {
    @Test func registerOpenSessionAndReadMe() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let res = try await s.send(.GET, "/v1/me", headers: d.headers)
            #expect(res.status == .ok)
            let me = try s.decode(MeResponse.self, res)
            #expect(me.deviceId == d.id)
            #expect(me.plan == "standard")
            #expect(me.allowance?.limitUSD == 1.0)
            #expect(me.limits.maxConcurrentJobs == 3)
            let device = try #require(try await DeviceRecord.find(d.id, on: s.app.db))
            #expect(device.attestation == "development")
            #expect(device.signingKey == d.signing.publicKey.x963Representation)
        }
    }

    @Test func requestsWithoutAValidTokenAreRefused() async throws {
        try await TestServer.with { s in
            #expect(try await s.send(.GET, "/v1/me").status == .unauthorized)
            var d = try await s.signIn()
            d.token = "not-a-token"
            let res = try await s.send(.GET, "/v1/voices", headers: d.headers)
            #expect(res.status == .unauthorized)
            #expect(s.errorCode(res) == "unauthorized")
        }
    }

    @Test func sessionsExpire() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            #expect(try await s.send(.GET, "/v1/me", headers: d.headers).status == .ok)
            s.clock.advance(61 * 60)
            #expect(try await s.send(.GET, "/v1/me", headers: d.headers).status == .unauthorized)
            var again = d
            again.token = try await s.session(d)
            #expect(try await s.send(.GET, "/v1/me", headers: again.headers).status == .ok)
        }
    }

    @Test func aWrongSignatureIsRefusedAndChallengesAreSingleUse() async throws {
        try await TestServer.with { s in
            let d = TestDevice()
            let c = try await s.challenge()
            let signingKey = d.signing.publicKey.x963Representation
            let encryptionKey = d.encryption.publicKey.x963Representation
            let other = P256.Signing.PrivateKey()
            let bad = try other.signature(
                for: DeviceCrypto.registrationMessage(nonce: c.nonce, signingKey: signingKey, encryptionKey: encryptionKey))
            let res = try await s.send(
                .POST, "/v1/devices",
                json: RegisterRequest(
                    signingKey: signingKey, encryptionKey: encryptionKey, challengeId: c.challengeId,
                    signature: bad.rawRepresentation, attestation: nil))
            #expect(res.status == .unauthorized)
            #expect(s.errorCode(res) == "signature_invalid")

            // The challenge was used up by the failed attempt.
            let good = try d.signing.signature(
                for: DeviceCrypto.registrationMessage(nonce: c.nonce, signingKey: signingKey, encryptionKey: encryptionKey))
            let retry = try await s.send(
                .POST, "/v1/devices",
                json: RegisterRequest(
                    signingKey: signingKey, encryptionKey: encryptionKey, challengeId: c.challengeId,
                    signature: good.rawRepresentation, attestation: nil))
            #expect(s.errorCode(retry) == "challenge_invalid")
        }
    }

    @Test func expiredChallengesAreRefused() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let c = try await s.challenge()
            s.clock.advance(301)
            let id = try #require(d.id)
            let res = try await s.send(
                .POST, "/v1/sessions",
                json: SessionRequest(
                    deviceId: id, challengeId: c.challengeId,
                    signature: try d.signing.signature(for: DeviceCrypto.sessionMessage(nonce: c.nonce, deviceID: id)).rawRepresentation,
                    attestation: nil))
            #expect(s.errorCode(res) == "challenge_invalid")
        }
    }

    @Test func aSessionNeedsTheDevicesOwnKey() async throws {
        try await TestServer.with { s in
            let a = try await s.signIn()
            var b = try await s.signIn()
            // b tries to open a session as a.
            b.id = a.id
            let c = try await s.challenge()
            let id = try #require(a.id)
            let res = try await s.send(
                .POST, "/v1/sessions",
                json: SessionRequest(
                    deviceId: id, challengeId: c.challengeId,
                    signature: try b.signing.signature(for: DeviceCrypto.sessionMessage(nonce: c.nonce, deviceID: id)).rawRepresentation,
                    attestation: nil))
            #expect(s.errorCode(res) == "signature_invalid")
        }
    }

    @Test func registeringTheSameKeyAgainReturnsTheSameDevice() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let again = try await s.signIn(TestDevice(signingCopyOf: d))
            #expect(again.id == d.id)
            #expect(try await DeviceRecord.query(on: s.app.db).count() == 1)
        }
    }

    @Test func invalidKeysAreRefused() async throws {
        try await TestServer.with { s in
            let c = try await s.challenge()
            let res = try await s.send(
                .POST, "/v1/devices",
                json: RegisterRequest(
                    signingKey: Data(repeating: 4, count: 65), encryptionKey: Data(repeating: 4, count: 65),
                    challengeId: c.challengeId, signature: Data(count: 64), attestation: nil))
            #expect(res.status == .badRequest)
            #expect(s.errorCode(res) == "invalid_request")
        }
    }

    @Test func appAttestModeRefusesToStartUntilImplemented() async throws {
        var config = ServerConfig()
        config.attestation = "appAttest"
        let app = try await Application.make(.testing)
        await #expect(throws: ConfigurationError.self) {
            try await configure(app, ServerSetup(config: config, database: .sqliteMemory, dataDirectory: FileManager.default.temporaryDirectory))
        }
        try await app.asyncShutdown()
    }

    @Test func theAttestationSeamCanRefuseRegistrations() async throws {
        let integrity = AppAttestIntegrity()
        await #expect(throws: APIError.self) {
            _ = try await integrity.verifyRegistration(
                RegistrationEvidence(nonce: Data(), signingKey: Data(), encryptionKey: Data(), attestation: nil))
        }
    }

    @Test func challengesAreRateLimitedPerAddress() async throws {
        var config = ServerConfig()
        config.limits.challengesPerMinutePerIP = 2
        try await TestServer.with(config: config) { s in
            #expect(try await s.send(.POST, "/v1/challenges").status == .ok)
            #expect(try await s.send(.POST, "/v1/challenges").status == .ok)
            let res = try await s.send(.POST, "/v1/challenges")
            #expect(res.status == .tooManyRequests)
            #expect(res.headers.first(name: .retryAfter) != nil)
        }
    }

    @Test func requestsAreRateLimitedPerDevice() async throws {
        var config = ServerConfig()
        config.limits.requestsPerMinute = 3
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            for _ in 0..<3 { #expect(try await s.send(.GET, "/v1/me", headers: d.headers).status == .ok) }
            let res = try await s.send(.GET, "/v1/me", headers: d.headers)
            #expect(s.errorCode(res) == "rate_limited")
            s.clock.advance(61)
            #expect(try await s.send(.GET, "/v1/me", headers: d.headers).status == .ok)
        }
    }
}

extension TestDevice {
    /// Same keys as `other`, not signed in.
    init(signingCopyOf other: TestDevice) {
        self.init(signing: other.signing, encryption: other.encryption)
    }
}
