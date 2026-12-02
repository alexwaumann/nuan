import Foundation
import Testing
import TranslateCore
import TranslateServerClient
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

/// The real client and pipeline when Nuan's server can't be reached: a job the user started ends
/// within seconds with "Can't reach Nuan's server..." (the app fails it with Try again; the share
/// extension leaves it for the app), keeps its server job id, and finishes on that same job once the
/// server is back, by Try again or by `recover()`.
@Suite("Unreachable server")
struct UnreachableServerPipelineTests {
    static let quick = ServerTimeouts(request: 1, check: 0.5)

    func env(
        _ url: URL, configuration: URLSessionConfiguration = .ephemeral, timeouts: ServerTimeouts = quick,
        role: ProcessRole = .app, paths: AppPaths = .temporary(), identity: InMemoryDeviceIdentityStore = InMemoryDeviceIdentityStore(),
        pollWait: Int = 25
    ) throws -> AppEnvironment {
        try AppEnvironment.hosted(
            paths: paths, darwinName: nil, serverURL: url, identity: identity, role: role,
            owner: role == .app ? "app" : "ext:share",
            options: PipelineOptions(deferWhenOffline: role == .shareExtension, pollWait: pollWait),
            sessionConfiguration: configuration, serverTimeouts: timeouts)
    }

    func env(_ server: StubNuanServer, role: ProcessRole = .app, timeouts: ServerTimeouts = quick, pollWait: Int = 25) throws
        -> AppEnvironment
    {
        try env(server.baseURL, configuration: server.configuration(), timeouts: timeouts, role: role, pollWait: pollWait)
    }

    /// The job's outcome and how long it took; fails the test instead of hanging past `limit`.
    func outcome(_ env: AppEnvironment, _ id: String, limit: Double = 10, sourceLocation: SourceLocation = #_sourceLocation)
        async throws -> (JobOutcome, Double)
    {
        let start = ContinuousClock.now
        enum Piece: Sendable {
            case settled(JobOutcome?)
            case timedOut
            case stopped
        }
        let (result, timedOut) = await withTaskGroup(of: Piece.self) { group -> (JobOutcome?, Bool) in
            group.addTask { .settled(await env.runner.settle(id)) }
            group.addTask {
                do { try await Task.sleep(for: .seconds(limit)) } catch { return .stopped }
                await env.runner.cancelAll()  // settle() waits for the job; stop it
                return .timedOut
            }
            var outcome: JobOutcome?
            var late = false
            while let piece = await group.next() {
                switch piece {
                case .settled(let o):
                    outcome = o
                    group.cancelAll()
                case .timedOut: late = true
                case .stopped: break
                }
            }
            return (outcome, late)
        }
        let d = ContinuousClock.now - start
        let seconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        guard let result, !timedOut else {
            Issue.record("the job was still running after \(limit) s", sourceLocation: sourceLocation)
            throw TimedOut()
        }
        return (result, seconds)
    }

    func message(_ env: AppEnvironment, _ id: String) throws -> Message { try #require(try env.database.messages.get(id)) }
    func row(_ env: AppEnvironment, _ id: String) throws -> MessageRow { try #require(try env.database.messages.row(id)) }

    // MARK: The app

    @Test func refusedTheMessageFailsAtOnceWithTryAgainWording() async throws {
        let env = try env(try SocketStubs.refusingURL(), timeouts: .standard)
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        let (result, seconds) = try await outcome(env, created.id)
        #expect(result == .failed(ServerMessages.unreachable))
        #expect(seconds < 3)
        let m = try message(env, created.id)
        #expect(m.status == .failed)
        #expect(m.error == ServerMessages.unreachable)
        #expect(try row(env, created.id).understandJobId != nil)
    }

    @Test func neverAnsweredTheMessageFailsAfterTheRequestLimit() async throws {
        let silent = try SilentServer()
        let env = try env(silent.url)
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        let (result, seconds) = try await outcome(env, created.id)
        #expect(result == .failed(ServerMessages.unreachable))
        #expect(seconds < 4)
        #expect(try row(env, created.id).understandJobId != nil)
    }

    /// The phone's case: signed in earlier, then the server stopped answering. Try again once it
    /// is back asks for the stored job (404), then creates it under that same id.
    @Test func neverAnsweredAfterSigningInThenTryAgainUsesTheSameJob() async throws {
        let server = StubNuanServer()
        let env = try env(server)
        _ = try await env.service.status()
        server.silent = true
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        let (result, seconds) = try await outcome(env, created.id)
        #expect(result == .failed(ServerMessages.unreachable))
        #expect(seconds < 4)
        let kept = try #require(try row(env, created.id).understandJobId)

        server.silent = false
        try await env.pipeline.reunderstand(created.id)
        _ = try await outcome(env, created.id)
        #expect(try message(env, created.id).status == .ready)
        #expect(server.createBodies.map(\.id) == [kept])
        #expect(server.requests("GET /v1/jobs/\(kept)").count >= 1)
        #expect(server.acknowledged == [kept])
    }

    @Test func recoverFinishesAMessageThatFailedOnlyBecauseTheServerWasAway() async throws {
        let server = StubNuanServer()
        server.setOutcome { _ in .hold }
        let env = try env(server)
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        // The job reached the server, then the server stopped answering during the long poll.
        try await waitUntil { server.jobs.count == 1 }
        let jobId = try #require(server.jobs.first?.id)
        server.silent = true
        let (result, seconds) = try await outcome(env, created.id)
        #expect(result == .failed(ServerMessages.unreachable))
        #expect(seconds < 4)
        #expect(try row(env, created.id).understandJobId == jobId)

        // Still away on the next activation: tried once more, fails the same way.
        let away = try await env.pipeline.recover()
        #expect(away.reattached == [created.id])
        _ = try await outcome(env, created.id)
        #expect(try message(env, created.id).error == ServerMessages.unreachable)

        // Back, and the job finished meanwhile: the next activation fetches it. No second job.
        server.silent = false
        server.finish(jobId)
        let report = try await env.pipeline.recover()
        #expect(report.reattached == [created.id])
        _ = try await outcome(env, created.id)
        let m = try message(env, created.id)
        #expect(m.status == .ready)
        #expect(m.error == nil)
        #expect(server.createBodies.count == 1)
        #expect(server.acknowledged == [jobId])
        // Nothing left to recover.
        #expect(try await env.pipeline.recover() == RecoveryReport())
    }

    @Test func otherFailuresAreNotRetriedByRecover() async throws {
        let server = StubNuanServer()
        server.refuseNext("POST /v1/jobs", status: 402, code: "allowance_exhausted")
        let env = try env(server)
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "x"))
        _ = try await outcome(env, created.id)
        #expect(try message(env, created.id).error == ServerMessages.allowanceUsed)
        #expect(try await env.pipeline.recover() == RecoveryReport())
    }

    @Test func aRenderTheServerCouldNotBeReachedForKeepsItsJobForTryAgain() async throws {
        let server = StubNuanServer()
        server.setOutcome { request in request.kind == .render ? .hold : StubNuanServer.defaultOutcome(request) }
        let env = try env(server)
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .reply, text: "I miss you", wantAudio: false))
        try await waitUntil { server.jobs.contains { $0.kind == .render } }
        let renderJob = try #require(server.jobs.first { $0.kind == .render }?.id)
        server.silent = true
        let (_, seconds) = try await outcome(env, created.id)
        #expect(seconds < 4)
        var m = try message(env, created.id)
        #expect(m.status == .ready)
        #expect(m.error == PipelineMessages.automaticRenderFailed(ServerMessages.unreachable))
        #expect(m.renders.isEmpty)
        let r = try row(env, created.id)
        #expect(r.pendingRenderJSON != nil)
        #expect(r.renderJobId == renderJob)

        server.silent = false
        server.finish(renderJob)
        try await env.pipeline.retry(created.id)
        _ = try await outcome(env, created.id)
        m = try message(env, created.id)
        #expect(m.error == nil)
        #expect(m.renders.count == 1)
        #expect(server.createBodies.filter { $0.kind == .render }.count == 1)
        #expect(try row(env, created.id).pendingRenderJSON == nil)
    }

    @Test func aKeptRenderIsFinishedByRecoverToo() async throws {
        let server = StubNuanServer()
        let env = try env(server)
        _ = try await env.service.status()
        server.setOutcome { request in request.kind == .render ? .hold : StubNuanServer.defaultOutcome(request) }
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .reply, text: "I miss you", wantAudio: false))
        try await waitUntil { server.jobs.contains { $0.kind == .render } }
        server.offline = true
        _ = try await outcome(env, created.id)
        #expect(try message(env, created.id).error == PipelineMessages.automaticRenderFailed(ServerMessages.unreachable))

        server.offline = false
        server.setOutcome(StubNuanServer.defaultOutcome)
        if let id = try row(env, created.id).renderJobId { server.finish(id) }
        #expect(try await env.pipeline.recover().reattached == [created.id])
        _ = try await outcome(env, created.id)
        let m = try message(env, created.id)
        #expect(m.error == nil)
        #expect(m.renders.count == 1)
        #expect(server.createBodies.filter { $0.kind == .render }.count == 1)
    }

    // MARK: The share extension

    @Test(arguments: [false, true])
    func theShareExtensionLeavesItForTheAppWithinSeconds(neverAnswers: Bool) async throws {
        let server = StubNuanServer()
        let paths = AppPaths.temporary()
        let identity = InMemoryDeviceIdentityStore()
        let ext = try env(server.baseURL, configuration: server.configuration(), role: .shareExtension, paths: paths, identity: identity)
        _ = try await ext.service.status()
        if neverAnswers { server.silent = true } else { server.offline = true }
        let created = try await ext.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        let (result, seconds) = try await outcome(ext, created.id)
        #expect(result == .deferred(ServerMessages.unreachable))
        #expect(seconds < 4)
        let m = try message(ext, created.id)
        #expect(m.status == .understanding)
        let kept = try #require(try row(ext, created.id).understandJobId)

        // Try again in the sheet once the server is back: the same job.
        server.silent = false
        server.offline = false
        try await ext.pipeline.retry(created.id)
        _ = try await outcome(ext, created.id)
        #expect(try message(ext, created.id).status == .ready)
        #expect(server.createBodies.map(\.id) == [kept])
    }

    @Test func aMessageTheShareExtensionLeftIsFinishedByTheApp() async throws {
        let server = StubNuanServer()
        let paths = AppPaths.temporary()
        let identity = InMemoryDeviceIdentityStore()
        let ext = try env(server.baseURL, configuration: server.configuration(), role: .shareExtension, paths: paths, identity: identity)
        server.silent = true
        let created = try await ext.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        #expect(try await outcome(ext, created.id).0 == .deferred(ServerMessages.unreachable))
        let kept = try #require(try row(ext, created.id).understandJobId)

        server.silent = false
        let app = try env(server.baseURL, configuration: server.configuration(), role: .app, paths: paths, identity: identity)
        #expect(try await app.pipeline.recover().reattached == [created.id])
        _ = try await outcome(app, created.id)
        #expect(try message(app, created.id).status == .ready)
        #expect(server.createBodies.map(\.id) == [kept])
    }

    // MARK: Slow is not unreachable

    @Test func aSlowJobIsNotTreatedAsAnUnreachableServer() async throws {
        let server = StubNuanServer()
        server.setOutcome { _ in .hold }
        // Each long poll holds 1 s, over three times the request limit, and the job takes about 3 s.
        let env = try env(server, timeouts: ServerTimeouts(request: 0.3, check: 0.2), pollWait: 1)
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        try await waitUntil { server.jobs.count == 1 }
        let jobId = try #require(server.jobs.first?.id)
        try await Task.sleep(for: .seconds(3))
        #expect(try message(env, created.id).status == .understanding)
        server.finish(jobId)
        let (result, _) = try await outcome(env, created.id)
        #expect(result == .finished)
        let m = try message(env, created.id)
        #expect(m.status == .ready)
        #expect(m.error == nil)
        #expect(server.requests("GET /healthz").count >= 5)
        #expect(server.createBodies.count == 1)
    }
}
