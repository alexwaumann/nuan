import Foundation
import Testing
import TranslateCore
import TranslateMedia
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

/// Jobs, leases, cancellation, suspension and recovery.
@Suite("Jobs and recovery")
struct JobTests {
    /// A later launch: its clock is past the dead process's lease.
    static let later: @Sendable () -> Date = { Date().addingTimeInterval(AppDatabase.leaseDuration + 5) }

    /// Starts a reply in a process that is then "killed" while a model call with `label` runs on
    /// the server (its lease is left to expire), relaunches on the same database file and server,
    /// recovers (which re-attaches to the server job), lets the server finish, and returns the
    /// relaunched harness and the message id.
    func killDuring(
        _ label: String, input: CreateMessageInput, file: (Harness) throws -> URL? = { _ in nil }
    ) async throws -> (dead: Harness, relaunched: Harness, id: String) {
        let dead = try Harness(owner: "ext:dead")
        dead.reasoning.hold(label)
        let created = try await dead.create(input, file: try file(dead))
        try await waitUntil { dead.reasoning.blockedCount == 1 }
        // The process dies: its polling stops and its lease is left to run out.
        await dead.runner.cancelAll()
        #expect(try dead.db.messages.claim(created.id, owner: "ext:dead", now: Date().addingTimeInterval(-120)))

        let relaunched = try dead.sibling(owner: "app")
        let report = try await relaunched.pipeline.recover()
        #expect(report.reattached == [created.id])
        #expect(report.resumed.isEmpty)
        dead.reasoning.release()
        _ = try await relaunched.settled(created.id)
        return (dead, relaunched, created.id)
    }

    @Test func resumesAfterAKillDuringUnderstand() async throws {
        let (dead, app, id) = try await killDuring(
            "understand", input: CreateMessageInput(direction: .reply, text: "I had fun"),
            file: { try $0.inbox(copying: Fixtures.media("source.m4a")) })
        let m = try #require(try app.db.messages.get(id))
        #expect(m.status == .ready)
        #expect(m.renders.count == 1)
        // Re-attaching is not a resume.
        #expect(try app.row(id).resumeCount == 0)
        #expect(try app.row(id).leaseOwner == nil)
        #expect(try app.row(id).understandJobId == nil)
        // Ingest finished before the kill: the relaunch does not extract again.
        #expect(app.mediaFiles().filter { $0.hasPrefix("source/") }.count == 1)
        // One understand job on the server, not two.
        #expect(app.reasoning.calls.map(\.label).sorted() == ["back-translation", "drift-check", "render", "understand"])
        #expect(app.service.createdJobIds.count == 2)
        #expect(try app.db.messages.renders(for: id).count == 1)
    }

    @Test func resumesAfterAKillBetweenUnderstandAndRenderWithoutUnderstandingAgain() async throws {
        let (dead, app, id) = try await killDuring("render", input: CreateMessageInput(direction: .reply, text: "I had fun"))
        let m = try #require(try app.db.messages.get(id))
        #expect(m.renders.count == 1)
        #expect(app.reasoning.calls("understand").count == 1)
        #expect(app.reasoning.calls("render").count == 1)
        #expect(try app.db.messages.renders(for: id).count == 1)
        #expect(try app.row(id).pendingRenderJSON == nil)
        #expect(try app.row(id).renderJobId == nil)
    }

    @Test func resumesAfterAKillMidRenderWithoutADuplicateRender() async throws {
        let (dead, app, id) = try await killDuring("back-translation", input: CreateMessageInput(direction: .reply, text: "I had fun"))
        #expect(try app.db.messages.renders(for: id).count == 1)
        #expect(app.reasoning.calls("understand").count == 1)
        #expect(app.reasoning.calls("render").count == 1)
        // The dead process's cancelled job wrote nothing more.
        #expect(try app.db.messages.renders(for: id).count == 1)
        #expect(try app.db.messages.get(id)?.status == .ready)
    }

    @Test func resumesAfterAKillMidIngest() async throws {
        let h = try Harness()
        let file = try h.inbox(copying: Fixtures.media("source.m4a"))
        // What a kill during extraction leaves: status extracting_audio, the original still in Inbox,
        // a partial scratch file, an expired lease.
        try Data("partial".utf8).write(to: h.paths.newTmpURL(ext: "m4a"))
        let id = try h.insertAbandoned(
            NewMessage(contactId: nil, direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .audio,
                       inputText: nil, pendingInputPath: h.paths.relativePath(of: file),
                       pendingRender: RenderRequest(targetLang: "th", tone: .auto)),
            status: .extractingAudio)
        let report = try await h.pipeline.recover()
        #expect(report.resumed == [id])
        let m = try await h.settled(id)
        #expect(m.status == .ready)
        #expect(m.audioMediaId != nil)
        #expect(m.renders.count == 1)
        #expect(h.files(in: h.paths.inbox).isEmpty)
        #expect(h.reasoning.calls("understand").count == 1)
    }

    @Test func aFinishedMessageWithAStaleLeaseIsLeftAlone() async throws {
        let h = try Harness()
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun")).id)
        _ = try h.db.messages.claim(m.id, owner: "ext:dead", now: Date().addingTimeInterval(-120))
        let report = try await h.pipeline.recover()
        #expect(report == RecoveryReport())
        #expect(try h.db.messages.renders(for: m.id).count == 1)
    }

    @Test func twoProcessesOnOneFileRunTheJobOnce() async throws {
        let reasoning = FakeReasoning()
        reasoning.hold("understand")
        let app = try Harness(reasoning: reasoning, owner: "app")
        let ext = try app.sibling(owner: "ext:share")
        #expect(app.db !== ext.db)
        let m = try app.db.messages.create(
            NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .text, inputText: "x"))
        async let a = app.runner.enqueue(m.id)
        async let b = ext.runner.enqueue(m.id)
        let (started1, started2) = await (a, b)
        #expect(started1 && started2)
        try await waitUntil { reasoning.blockedCount == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(reasoning.blockedCount == 1)
        reasoning.release()
        let outcomes = [await app.runner.settle(m.id), await ext.runner.settle(m.id)]
        #expect(outcomes.filter { $0 == .finished }.count == 1)
        #expect(outcomes.filter { $0 == .skipped }.count == 1)
        #expect(reasoning.calls("understand").count == 1)
        #expect(try app.db.messages.get(m.id)?.status == .ready)
        #expect(try ext.row(m.id).leaseOwner == nil)
    }

    @Test func aLiveLeaseHeldElsewhereBlocksActionsAndRecovery() async throws {
        let h = try Harness()
        let m = try h.db.messages.create(
            NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .text, inputText: "x"))
        #expect(try h.db.messages.claim(m.id, owner: "ext:other", now: Date()))
        await expectPipelineError(.conflict, "This message is still being processed.") { try await h.pipeline.reunderstand(m.id) }
        #expect(try await h.pipeline.recover() == RecoveryReport())
        #expect(await h.runner.enqueue(m.id))
        #expect(await h.runner.settle(m.id) == .skipped)
        #expect(h.reasoning.calls.isEmpty)
    }

    @Test func losingTheLeaseStopsTheJobAndLeavesItResumable() async throws {
        let h = try Harness(options: PipelineOptions(lease: LeaseTiming(duration: 30, renewInterval: 0.05)))
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        try await waitUntil { h.reasoning.blockedCount == 1 }
        #expect(try h.row(created.id).leaseOwner == "app")
        // Another process takes over (e.g. after this one was suspended past the lease).
        try h.db.messages.release(created.id, owner: "app")
        #expect(try h.db.messages.claim(created.id, owner: "ext:thief", now: Date()))
        #expect(await h.runner.settle(created.id) == .leaseLost)
        let row = try h.row(created.id)
        #expect(row.status == .understanding)
        #expect(row.error == nil)
        #expect(row.leaseOwner == "ext:thief")

        h.reasoning.release()
        try h.db.messages.release(created.id, owner: "ext:thief")
        #expect(try await h.pipeline.recover().reattached == [created.id])
        #expect(try await h.settled(created.id).status == .ready)
        #expect(h.reasoning.calls("understand").count == 1)
    }

    @Test func leaseIsRenewedWhileTheJobRuns() async throws {
        let h = try Harness(options: PipelineOptions(lease: LeaseTiming(duration: 30, renewInterval: 0.05)))
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        try await waitUntil { h.reasoning.blockedCount == 1 }
        let first = try #require(try h.row(created.id).leaseUntil)
        try await waitUntil { (try h.row(created.id).leaseUntil ?? 0) > first }
        h.reasoning.release()
        #expect(await h.runner.settle(created.id) == .finished)
        #expect(try h.row(created.id).leaseUntil == nil)
    }

    @Test func cancellationLeavesTheMessageResumable() async throws {
        let h = try Harness()
        h.reasoning.hold("render")
        let created = try await h.create(CreateMessageInput(direction: .reply, text: "I had fun"))
        try await waitUntil { h.reasoning.blockedCount == 1 }
        await h.runner.cancel(created.id)
        #expect(await h.runner.lastOutcome(created.id) == .cancelled)
        let row = try h.row(created.id)
        #expect(row.status == .ready)
        #expect(row.error == nil)
        #expect(row.pendingRenderJSON != nil)
        #expect(row.leaseOwner == nil)
        #expect(try h.db.messages.recoverable(now: Date()).map(\.id) == [created.id])

        #expect(row.renderJobId != nil)

        h.reasoning.release()
        #expect(try await h.pipeline.recover().reattached == [created.id])
        let m = try await h.settled(created.id)
        #expect(m.renders.count == 1)
        #expect(h.reasoning.calls("understand").count == 1)
        // The render job that kept running on the server is the one used.
        #expect(h.reasoning.calls("render").count == 1)
    }

    @Test func cancelAllWhileWaitingForASlot() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        var ids: [String] = []
        for i in 0..<4 { ids.append(try await h.create(CreateMessageInput(direction: .understand, text: "m\(i)")).id) }
        try await waitUntil { h.reasoning.blockedCount == 3 }
        await h.runner.cancelAll()
        #expect(await h.runner.busyMessageIds.isEmpty)
        for id in ids {
            #expect(try h.row(id).status != .failed)
            #expect(try h.row(id).leaseOwner == nil)
        }
        #expect(try h.db.messages.recoverable(now: Date()).count == 4)
    }

    @Test func deleteCancelsTheRunningJobAndRemovesEverything() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let file = try h.inbox(copying: Fixtures.media("source.m4a"))
        let created = try await h.create(CreateMessageInput(direction: .understand), file: file)
        try await waitUntil { h.reasoning.blockedCount == 1 }
        #expect(!h.mediaFiles().isEmpty)
        try await h.pipeline.deleteMessage(created.id)
        #expect(await h.runner.lastOutcome(created.id) == .cancelled)
        #expect(try h.db.messages.get(created.id) == nil)
        #expect(h.mediaFiles().isEmpty)
        #expect(try h.db.mediaRows.forMessage(created.id).isEmpty)
    }

    @Test func recoverStopsAfterTwoResumesAndTryAgainResetsTheCount() async throws {
        let h = try Harness()
        let new = NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .text, inputText: "x")
        let once = try h.insertAbandoned(new, status: .understanding, resumeCount: 1)
        let exhausted = try h.insertAbandoned(new, status: .understanding, resumeCount: 2)
        let report = try await h.pipeline.recover()
        #expect(report.resumed == [once])
        #expect(report.failed == [exhausted])
        await h.runner.settleAll()
        #expect(try h.row(once).status == .ready)
        #expect(try h.row(once).resumeCount == 2)
        let failed = try h.row(exhausted)
        #expect(failed.status == .failed)
        #expect(failed.error == "Interrupted before it finished. Tap Try again.")

        try await h.pipeline.reunderstand(exhausted)
        #expect(try h.row(exhausted).resumeCount == 0)
        #expect(try await h.settled(exhausted).status == .ready)
    }

    @Test func aReplyInterruptedTooOftenFailsAndTryAgainFinishesTheRender() async throws {
        let h = try Harness()
        let id = try h.insertAbandoned(
            NewMessage(contactId: nil, direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .text, inputText: "I had fun",
                       pendingRender: RenderRequest(targetLang: "th", tone: .auto)),
            status: .understanding, resumeCount: 2)
        #expect(try await h.pipeline.recover().failed == [id])
        try await h.pipeline.reunderstand(id)
        let m = try await h.settled(id)
        #expect(m.status == .ready)
        #expect(m.renders.count == 1)
    }

    @Test func missingInboxFileWithNothingElseFailsAsGone() async throws {
        let h = try Harness()
        let new = NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .audio,
                             inputText: nil, pendingInputPath: "Inbox/vanished.m4a")
        let viaRecover = try h.insertAbandoned(new, status: .queued)
        #expect(try await h.pipeline.recover().failed == [viaRecover])
        #expect(try h.row(viaRecover).error == PipelineMessages.originalGone)
        #expect(try h.row(viaRecover).pendingInputPath == nil)

        let viaJob = try h.db.messages.create(new).id
        await h.runner.enqueue(viaJob)
        let m = try await h.settled(viaJob)
        #expect(m.status == .failed)
        #expect(m.error == "The original file is gone (it was removed before it could be processed). Please share it again.")
        #expect(h.reasoning.calls.isEmpty)
    }

    @Test func staleLeaseOfThisProcessKindIsReleasedOnRecover() async throws {
        let h = try Harness()
        let m = try h.db.messages.create(
            NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .text, inputText: "x"))
        // A previous run of the app was killed seconds ago, still "holding" the lease.
        #expect(try h.db.messages.claim(m.id, owner: "app", now: Date()))
        #expect(try await h.pipeline.recover().resumed == [m.id])
        #expect(try await h.settled(m.id).status == .ready)
    }

    @Test func atMostThreeJobsRunAtOnce() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        var ids: [String] = []
        for i in 0..<6 { ids.append(try await h.create(CreateMessageInput(direction: .understand, text: "m\(i)")).id) }
        try await waitUntil { h.reasoning.blockedCount == 3 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(h.reasoning.blockedCount == 3)
        #expect(await h.runner.busyMessageIds.count == 6)
        #expect(await !h.runner.enqueue(ids[0]))
        h.reasoning.release()
        await h.runner.settleAll()
        #expect(h.reasoning.maxInFlight == 3)
        for id in ids { #expect(try h.row(id).status == .ready) }
    }

    @Test func offlineInTheShareExtensionLeavesTheMessageForTheApp() async throws {
        let ext = try Harness(role: .shareExtension)
        #expect(ext.env.owner.hasPrefix("ext:"))
        ext.service.unreachable = true
        let created = try await ext.create(CreateMessageInput(direction: .reply, text: "I had fun"))
        #expect(await ext.runner.settle(created.id) == .deferred(ServerMessages.unreachable))
        let row = try ext.row(created.id)
        #expect(row.status == .understanding)
        #expect(row.error == nil)
        #expect(row.leaseOwner == nil)
        // The id was stored before the request went out.
        let jobId = try #require(row.understandJobId)

        ext.service.unreachable = false
        let app = try ext.sibling(owner: "app")
        #expect(try await app.pipeline.recover().reattached == [created.id])
        let m = try await app.settled(created.id)
        #expect(m.status == .ready)
        #expect(m.renders.count == 1)
        // The create that never arrived went out again under the same id.
        #expect(app.service.createRequests.filter { $0.kind == .understand }.map(\.id) == [jobId])

        // In the app, offline fails the message (the user taps Try again).
        let inApp = try Harness()
        inApp.service.unreachable = true
        let failed = try await inApp.settled(try await inApp.create(CreateMessageInput(direction: .understand, text: "x")).id)
        #expect(failed.status == .failed)
        #expect(failed.error == ServerMessages.unreachable)
    }

    @Test func backgroundActivityWrapsEachJob() async throws {
        final class Recorder: BackgroundActivity, @unchecked Sendable {
            let lock = NSLock()
            var events: [String] = []
            func begin(messageId: String, title: String, userInitiated: Bool) -> BackgroundActivityToken? {
                lock.withLock { events.append("begin \(title) \(userInitiated)") }
                return BackgroundActivityToken(messageId: messageId)
            }
            func update(_ token: BackgroundActivityToken, stage: Stage.Key) {
                lock.withLock { events.append(stage.rawValue) }
            }
            func end(_ token: BackgroundActivityToken, outcome: JobOutcome) {
                lock.withLock { events.append("end \(outcome)") }
            }
        }
        let recorder = Recorder()
        let paths = AppPaths.temporary()
        let env = try AppEnvironment.fake(paths: paths, background: recorder)
        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .reply, text: "I had fun", wantAudio: false))
        await env.runner.settle(m.id)
        #expect(recorder.lock.withLock { recorder.events } == ["begin Writing your reply true", "understanding", "rendering", "end finished"])
    }
}
