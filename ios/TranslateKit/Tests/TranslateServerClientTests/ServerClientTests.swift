import CryptoKit
import Foundation
import Testing
import TranslateCore
import TranslateTestSupport
@testable import TranslateServerClient

@Suite struct ServerClientTests {
    let server = StubNuanServer()
    let identity = InMemoryDeviceIdentityStore()

    func client() -> ServerClient {
        ServerClient(baseURL: server.baseURL, identity: identity, configuration: server.configuration())
    }

    static func understand(_ id: String = UUID().uuidString.lowercased()) -> JobRequest {
        JobRequest(
            id: id,
            understand: UnderstandJobInput(
                direction: .understand, owner: OwnerProfile(lang: "en", gender: .male), sourceLang: "th", targetLang: "en",
                text: "คิดถึงนะ"))
    }

    @Test func registersOnceAndSignsInWithTheStoredKeys() async throws {
        let c = client()
        let id = try await c.deviceId()
        #expect(UUID(uuidString: id) != nil)
        #expect(try identity.load()?.deviceId == id)
        _ = try await c.status()
        // A second client (the share extension) with the same keys is the same device.
        let other = ServerClient(baseURL: server.baseURL, identity: identity, configuration: server.configuration())
        #expect(try await other.deviceId() == id)
        _ = try await other.voices()
        #expect(server.deviceCount == 1)
        #expect(server.requests("POST /v1/devices").count == 1)
        #expect(server.requests("POST /v1/sessions").count == 2)
    }

    @Test func theKeysAreTwoDistinctP256KeysAndSurviveAReload() throws {
        let stored = try identity.loadOrCreate()
        #expect(stored.signingPublicKey.count == 65)
        #expect(stored.encryptionPublicKey.count == 65)
        #expect(stored.signingPublicKey != stored.encryptionPublicKey)
        let again = try identity.loadOrCreate()
        #expect(again.signingPublicKey == stored.signingPublicKey)
        // Two processes racing: the first stored identity wins for both.
        let racer = try identity.insertIfAbsent(.generate())
        #expect(racer.signingPublicKey == stored.signingPublicKey)
    }

    @Test func anExpiredSessionIsRenewedAndTheRequestRepeated() async throws {
        let c = client()
        _ = try await c.status()
        server.expireSessions()
        let me = try await c.status()
        #expect(me.plan == "standard")
        #expect(server.requests("GET /v1/me").count == 3)
        #expect(server.requests("POST /v1/sessions").count == 2)
    }

    @Test func aServerThatForgotTheDeviceGetsItRegisteredAgain() async throws {
        let c = client()
        let first = try await c.deviceId()
        _ = try await c.status()
        server.forgetEverything()
        _ = try await c.status()
        let second = try await c.deviceId()
        #expect(first != second)
        #expect(server.requests("POST /v1/devices").count == 2)
        #expect(try identity.load()?.deviceId == second)
    }

    @Test func aJobIsCreatedOncePolledDecryptedAndAcknowledged() async throws {
        let c = client()
        server.setOutcome { _ in .hold }
        let request = Self.understand()
        let created = try await c.createJob(request)
        #expect(created.status == .running)
        // Resubmitting the same id creates nothing.
        let again = try await c.createJob(request)
        #expect(again.id == created.id)
        #expect(server.jobs.count == 1)

        let id = created.id
        Task {
            try await Task.sleep(for: .milliseconds(100))
            server.finish(id)
        }
        let done = try await c.job(id, wait: 5)
        #expect(done.status == .succeeded)
        #expect(server.requests("GET /v1/jobs/\(id)?wait=5").count == 1)
        let result = try c.open(done)
        #expect(result.kind == "understand")
        #expect(result.intent == StubNuanServer.sampleIntent)
        try await c.acknowledge(id)
        #expect(server.acknowledged == [id])
        #expect(try await c.job(id, wait: 0).status == .acknowledged)
    }

    @Test func aResultSealedToAnotherDeviceDoesNotOpen() async throws {
        let c = client()
        let view = try await c.createJob(Self.understand())
        var tampered = view
        let otherKey = P256.KeyAgreement.PrivateKey()
        tampered.result = try DeviceCrypto.seal(Data("{}".utf8), to: otherKey.publicKey, jobId: view.id)
        #expect(throws: ServerError.self) { try c.open(tampered) }
        // The job id is bound to the result too.
        var renamed = view
        renamed.id = UUID().uuidString.lowercased()
        #expect(throws: ServerError.self) { try c.open(renamed) }
    }

    @Test func aRenderResultCarriesTheSpeechAsWAV() async throws {
        let c = client()
        let intent = StubNuanServer.sampleIntent
        let request = JobRequest(
            id: UUID().uuidString,
            render: RenderJobInput(
                direction: .reply, owner: OwnerProfile(lang: "en", gender: .male), targetLang: "th", intent: intent,
                register: .casual, speech: VoiceChoice(provider: .gemini, voiceId: "Kore")))
        let view = try await c.createJob(request)
        let result = try c.open(try await c.job(view.id, wait: 0))
        #expect(result.render?.voice?.label == "Kore · Gemini")
        #expect(result.audio?.data.starts(with: Data("RIFF".utf8)) == true)
        // The body went out as the contract says.
        let sent = try #require(server.createBodies.first)
        #expect(sent.render?.speech == VoiceChoice(provider: .gemini, voiceId: "Kore"))
        #expect(sent.understand == nil)
    }

    @Test func anUnknownJobIsNotFound() async throws {
        let c = client()
        await #expect(throws: ServerError(code: "not_found", message: "No such job.", status: 404)) {
            _ = try await c.job(UUID().uuidString, wait: 0)
        }
    }

    @Test func voicesAndSamplesComeFromTheServer() async throws {
        let c = client()
        let catalog = try await c.voices()
        #expect(catalog.voices.map(\.label) == ["Kore", "Alex"])
        #expect(catalog.voices.last?.granted == true)
        let wav = try await c.sample(path: try #require(catalog.voices.first?.samples["th"]))
        #expect(wav.starts(with: Data("RIFF".utf8)))
        await #expect(throws: ServerError.self) { _ = try await c.sample(path: "/v1/voices/gemini/Puck/samples/th") }
    }

    @Test func thePlanAndAllowance() async throws {
        let c = client()
        let me = try await c.status()
        #expect(me.plan == "standard")
        #expect(me.allowance?.usedFraction == 0.25)
        server.setPlan("unlimited")
        let unlimited = try await c.status()
        #expect(unlimited.isUnlimited)
        #expect(unlimited.allowance == nil)
    }

    @Test func noConnectionIsUnreachableAndKeepsNoPartialState() async throws {
        let c = client()
        server.offline = true
        do {
            _ = try await c.createJob(Self.understand())
            Issue.record("expected a failure")
        } catch let e as ServerError {
            #expect(e.isUnreachable)
            #expect(e.errorDescription == ServerMessages.unreachable)
        }
        #expect(try identity.load()?.deviceId == nil)
        server.offline = false
        _ = try await c.createJob(Self.understand())
    }

    @Test func errorAnswersCarryTheirCodeAndTheAppsWording() async throws {
        let c = client()
        _ = try await c.status()
        let cases: [(Int, String, String)] = [
            (402, "allowance_exhausted", ServerMessages.allowanceUsed),
            (429, "rate_limited", ServerMessages.rateLimited),
            (429, "too_many_jobs", ServerMessages.tooManyJobs),
            (503, "server_busy", ServerMessages.serverBusy),
            (403, "voice_not_allowed", ServerMessages.voiceNotAllowed),
            (500, "internal_error", ServerMessages.internalError),
        ]
        for (status, code, wording) in cases {
            server.refuseNext("POST /v1/jobs", status: status, code: code)
            do {
                _ = try await c.createJob(Self.understand())
                Issue.record("expected \(code)")
            } catch let e as ServerError {
                #expect(e.code == code)
                #expect(e.status == status)
                #expect(e.errorDescription == wording)
                #expect(e.refusedBeforeCreating == (status < 500))
            }
        }
        // Validation errors keep the server's own wording.
        server.refuseNext("POST /v1/jobs", status: 413, code: "audio_too_long")
        await #expect(throws: ServerError(code: "audio_too_long", message: "refused", status: 413)) {
            _ = try await c.createJob(Self.understand())
        }
        #expect(ServerError(code: "audio_too_long", message: "The audio is longer than 10 minutes.", status: 413).errorDescription
            == "The audio is longer than 10 minutes.")
        #expect(!ServerMessages.isRetryable(ServerError(code: "allowance_exhausted", status: 402)))
        #expect(ServerMessages.isRetryable(ServerError.unreachable()))
    }

    @Test func aDeviceThatCannotRegisterSaysSo() async throws {
        server.refuseNext("POST /v1/devices", status: 401, code: "signature_invalid")
        do {
            _ = try await client().status()
            Issue.record("expected a failure")
        } catch let e as ServerError {
            #expect(e.errorDescription == ServerMessages.notRegistered)
        }
    }

    @Test func theServerURLComesFromInfoPlistWithASafeDefault() {
        #expect(ServerConfiguration.url(from: nil) == ServerConfiguration.defaultURL)
        #expect(ServerConfiguration.defaultURL.absoluteString == "http://localhost:8080")
        #expect(ServerConfiguration.url(from: ["NuanServerURL": "$(NUAN_SERVER_URL)"]) == ServerConfiguration.defaultURL)
        #expect(ServerConfiguration.url(from: ["NuanServerURL": "ftp://x"]) == ServerConfiguration.defaultURL)
        #expect(ServerConfiguration.url(from: ["NuanServerURL": " http://my-mac.local:8080 "]).absoluteString == "http://my-mac.local:8080")
    }

    @Test func pathsJoinTheBaseURL() {
        let c = ServerClient(baseURL: URL(string: "http://h:8080/api/")!, identity: identity)
        #expect(c.url("/v1/voices/gemini/Kore/samples/th", query: [])?.absoluteString == "http://h:8080/api/v1/voices/gemini/Kore/samples/th")
        #expect(c.url("v1/jobs/x", query: [URLQueryItem(name: "wait", value: "25")])?.absoluteString == "http://h:8080/api/v1/jobs/x?wait=25")
    }

    @Test func messagesSignedForTheContract() throws {
        let nonce = Data(repeating: 7, count: 32)
        let message = DeviceCrypto.sessionMessage(nonce: nonce, deviceId: "42E55890-EAF1-47A8-A916-46F9828E90A4")
        #expect(String(decoding: message, as: UTF8.self) == "nuan-session-v1\n\(nonce.base64EncodedString())\n42e55890-eaf1-47a8-a916-46f9828e90a4")
        let reg = DeviceCrypto.registrationMessage(nonce: nonce, signingKey: Data([1]), encryptionKey: Data([2]))
        #expect(String(decoding: reg, as: UTF8.self) == "nuan-register-v1\n\(nonce.base64EncodedString())\nAQ==\nAg==")
    }

    /// The real Keychain, where the test host has keychain access (the simulator). On a Mac the
    /// tests never write to the login keychain.
    @Test func keychainStoreKeepsOneIdentity() throws {
        #if os(iOS)
        let store = KeychainDeviceIdentityStore(service: "Nuan.Tests.\(UUID().uuidString)", accessGroup: nil)
        do {
            try store.delete()
        } catch let e as DeviceKeychainError where e.isMissingEntitlement {
            return
        }
        defer { try? store.delete() }
        let first = try store.loadOrCreate()
        let second = try store.insertIfAbsent(.generate())
        #expect(second.signingPublicKey == first.signingPublicKey)
        try store.setDeviceId("ABC")
        #expect(try store.load()?.deviceId == "ABC")
        #expect(try store.load()?.encryptionPublicKey == first.encryptionPublicKey)
        #endif
    }
}
