import Foundation
import Testing
import TranslateCore
import TranslateTestSupport
@testable import TranslateServerClient

/// An unreachable server is reported quickly ("Can't reach Nuan's server..."), in both shapes:
/// nothing listening (refused at once) and a connection that is accepted but never answered. A
/// server that is only holding the answer (a long poll on a slow job) is not mistaken for one.
@Suite struct UnreachableServerTests {
    /// Short limits so the tests run in about a second; `ServerTimeouts.standard` is 10 s and 5 s.
    static let quick = ServerTimeouts(request: 1, check: 0.5)

    static func elapsed(_ body: () async throws -> Void) async -> (error: (any Error)?, seconds: Double) {
        let start = ContinuousClock.now
        var failure: (any Error)?
        do { try await body() } catch { failure = error }
        let d = ContinuousClock.now - start
        return (failure, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
    }

    static func expectUnreachable(_ error: (any Error)?, sourceLocation: SourceLocation = #_sourceLocation) {
        let e = error as? ServerError
        #expect(e?.isUnreachable == true, "got \(String(describing: error))", sourceLocation: sourceLocation)
        #expect(e?.errorDescription == ServerMessages.unreachable, sourceLocation: sourceLocation)
    }

    static func understand() -> JobRequest { ServerClientTests.understand() }

    // MARK: Nothing listening

    @Test func aRefusedConnectionFailsAtOnceWithTheStandardLimits() async throws {
        let client = ServerClient(baseURL: try SocketStubs.refusingURL(), identity: InMemoryDeviceIdentityStore())
        let status = await Self.elapsed { _ = try await client.status() }
        Self.expectUnreachable(status.error)
        #expect(status.seconds < 2)
        let create = await Self.elapsed { _ = try await client.createJob(Self.understand()) }
        Self.expectUnreachable(create.error)
        #expect(create.seconds < 2)
    }

    // MARK: Accepted, never answered

    @Test func aServerThatNeverAnswersFailsAfterTheRequestLimit() async throws {
        let silent = try SilentServer()
        let client = ServerClient(baseURL: silent.url, identity: InMemoryDeviceIdentityStore(), timeouts: Self.quick)
        let status = await Self.elapsed { _ = try await client.status() }
        Self.expectUnreachable(status.error)
        #expect(status.seconds >= 0.9 && status.seconds < 4)
        #expect(silent.connections >= 1)
        // Creating a job signs in first; that is where it stops.
        let create = await Self.elapsed { _ = try await client.createJob(Self.understand()) }
        Self.expectUnreachable(create.error)
        #expect(create.seconds < 4)
    }

    /// The shipped limits: a sign-in to a silent server gives up after `ServerTimeouts.standard.request`.
    @Test func withTheStandardLimitsASilentServerFailsWithinTenSeconds() async throws {
        let silent = try SilentServer()
        let client = ServerClient(baseURL: silent.url, identity: InMemoryDeviceIdentityStore())
        #expect(client.timeouts == ServerTimeouts(request: 10, check: 5))
        let status = await Self.elapsed { _ = try await client.status() }
        Self.expectUnreachable(status.error)
        #expect(status.seconds >= 9.5 && status.seconds < 13)
    }

    @Test func aHeldRequestStopsWhenTheServerStopsAnswering() async throws {
        let server = StubNuanServer()
        let client = ServerClient(
            baseURL: server.baseURL, identity: InMemoryDeviceIdentityStore(), configuration: server.configuration(), timeouts: Self.quick)
        _ = try await client.status()  // signed in while the server answered
        server.setOutcome { _ in .hold }
        let job = try await client.createJob(Self.understand())

        server.silent = true
        // The long poll would wait 25 s + 30 s; the check notices within check + request.
        let poll = await Self.elapsed { _ = try await client.job(job.id, wait: 25) }
        Self.expectUnreachable(poll.error)
        #expect(poll.seconds < 3)
        #expect(server.requests("GET /healthz").count >= 1)

        // Creating a job (limit 180 s) and a live turn (75 s) stop the same way.
        let create = await Self.elapsed { _ = try await client.createJob(Self.understand()) }
        Self.expectUnreachable(create.error)
        #expect(create.seconds < 3)
        let turn = await Self.elapsed { _ = try await client.liveTurn(LiveClientTests.turn()) }
        Self.expectUnreachable(turn.error)
        #expect(turn.seconds < 3)
        let speech = await Self.elapsed {
            _ = try await client.liveSpeech(
                LiveSpeechRequest(text: "สวัสดี", lang: "th", voice: VoiceChoice(provider: .elevenlabs, voiceId: "OwnVoice0000000000001")))
        }
        Self.expectUnreachable(speech.error)
        #expect(speech.seconds < 3)
    }

    @Test func aRefusedHeldRequestFailsAtOnce() async throws {
        let server = StubNuanServer()
        let client = ServerClient(
            baseURL: server.baseURL, identity: InMemoryDeviceIdentityStore(), configuration: server.configuration())
        _ = try await client.status()
        server.setOutcome { _ in .hold }
        let job = try await client.createJob(Self.understand())
        server.offline = true
        let poll = await Self.elapsed { _ = try await client.job(job.id, wait: 25) }
        Self.expectUnreachable(poll.error)
        #expect(poll.seconds < 1)
    }

    // MARK: Slow, not unreachable

    @Test func aLongPollOnASlowJobIsNotMistakenForAnUnreachableServer() async throws {
        let server = StubNuanServer()
        let client = ServerClient(
            baseURL: server.baseURL, identity: InMemoryDeviceIdentityStore(), configuration: server.configuration(),
            timeouts: ServerTimeouts(request: 0.3, check: 0.2))
        server.setOutcome { _ in .hold }
        let job = try await client.createJob(Self.understand())
        // The server holds the answer for the whole wait, several times the request limit.
        let held = await Self.elapsed {
            let view = try await client.job(job.id, wait: 2)
            #expect(view.status == .running)
        }
        #expect(held.error == nil)
        #expect(held.seconds >= 1.9)
        #expect(server.requests("GET /healthz").count >= 3)

        Task {
            try? await Task.sleep(for: .milliseconds(500))
            server.finish(job.id)
        }
        let done = try await client.job(job.id, wait: 2)
        #expect(done.status == .succeeded)
        #expect(try client.open(done).intent == StubNuanServer.sampleIntent)
    }

    @Test func theCheckIsOnlyMadeForRequestsTheServerMayHold() async throws {
        let server = StubNuanServer()
        let client = ServerClient(
            baseURL: server.baseURL, identity: InMemoryDeviceIdentityStore(), configuration: server.configuration(), timeouts: Self.quick)
        _ = try await client.status()
        let job = try await client.createJob(Self.understand())
        _ = try await client.job(job.id, wait: 0)
        _ = try await client.job(job.id, wait: 25)
        #expect(server.requests("GET /healthz").isEmpty)
    }
}
