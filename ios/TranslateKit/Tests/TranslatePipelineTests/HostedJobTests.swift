import Foundation
import Testing
import TranslateCore
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

/// Understand and render as server jobs: ids stored before sending, re-attaching, lost jobs,
/// refusals, failed jobs, voices.
@Suite("Server jobs")
struct HostedJobTests {
    @Test func theJobIdIsStoredBeforeTheRequestAndTheResultIsAcknowledged() async throws {
        let h = try Harness()
        h.service.unreachable = true
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "คิดถึง"))
        let failed = try await h.settled(created.id)
        #expect(failed.status == .failed)
        let kept = try #require(try h.row(created.id).understandJobId)
        #expect(UUID(uuidString: kept) != nil)

        // Try again attaches to that id: the server never saw it, so it is sent once, under that id.
        h.service.unreachable = false
        try await h.pipeline.reunderstand(created.id)
        let m = try await h.settled(created.id)
        #expect(m.status == .ready)
        #expect(h.service.createRequests.map(\.id) == [kept])
        #expect(h.service.acknowledged == [kept])
        #expect(try h.row(created.id).understandJobId == nil)
    }

    @Test func tryAgainAfterTheConnectionDroppedUsesTheRunningJob() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        try await waitUntil { h.reasoning.blockedCount == 1 }
        h.service.unreachable = true
        let failed = try await h.settled(created.id)
        #expect(failed.error == ServerMessages.unreachable)
        let jobId = try #require(try h.row(created.id).understandJobId)

        h.service.unreachable = false
        h.reasoning.release()
        try await h.pipeline.reunderstand(created.id)
        #expect(try await h.settled(created.id).status == .ready)
        #expect(h.reasoning.calls("understand").count == 1)
        #expect(h.service.createdJobIds == [jobId])
    }

    @Test func theStrongerModelIsANewJob() async throws {
        let h = try Harness()
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, text: "x")).id)
        try await h.pipeline.reunderstand(m.id, smart: true)
        _ = try await h.settled(m.id)
        let understands = h.service.createRequests.filter { $0.kind == .understand }
        #expect(understands.count == 2)
        #expect(Set(understands.map(\.id)).count == 2)
        #expect(understands.last?.understand?.smart == true)
    }

    @Test func reattachingDoesNotCountAgainstTheResumeLimit() async throws {
        let h = try Harness()
        let id = try h.insertAbandoned(
            NewMessage(contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .text, inputText: "x"),
            status: .understanding, resumeCount: 2)
        try h.db.messages.update(id) { $0.understandJobId = UUID().uuidString.lowercased() }
        let report = try await h.pipeline.recover()
        #expect(report.reattached == [id])
        #expect(report.failed.isEmpty)
        let m = try await h.settled(id)
        #expect(m.status == .ready)
        #expect(try h.row(id).resumeCount == 2)
    }

    @Test func aLostJobIsSentAgainWithANewId() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        try await waitUntil { h.reasoning.blockedCount == 1 }
        let first = try #require(try h.row(created.id).understandJobId)
        h.service.markLost(first)
        try await waitUntil { h.service.createdJobIds.count == 2 }
        let second = try #require(try h.row(created.id).understandJobId)
        #expect(second != first)
        h.reasoning.release()
        #expect(try await h.settled(created.id).status == .ready)
        #expect(try h.row(created.id).understandJobId == nil)
    }

    @Test func aServerThatForgotTheJobGetsItAgain() async throws {
        let h = try Harness()
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        try await waitUntil { h.reasoning.blockedCount == 1 }
        h.service.forgetAllJobs()
        h.reasoning.release()
        #expect(try await h.settled(created.id).status == .ready)
        #expect(h.service.createRequests.count == 2)
    }

    @Test func aJobLostTooOftenFailsWithClearWording() async throws {
        let h = try Harness(options: PipelineOptions(maxJobResubmits: 1))
        h.reasoning.hold("understand")
        let created = try await h.create(CreateMessageInput(direction: .understand, text: "x"))
        for round in 1...2 {
            try await waitUntil { h.service.createdJobIds.count == round && h.reasoning.blockedCount >= 1 }
            if let id = try h.row(created.id).understandJobId { h.service.markLost(id) }
        }
        let m = try await h.settled(created.id)
        #expect(m.status == .failed)
        #expect(m.error == ServerMessages.jobLost)
        #expect(try h.row(created.id).understandJobId == nil)
        h.reasoning.release()
    }

    @Test func aRefusedJobFailsTheMessageWithTheAppsWordingAndForgetsTheId() async throws {
        let cases: [(ServerError, String)] = [
            (ServerError(code: "allowance_exhausted", message: "x", status: 402), ServerMessages.allowanceUsed),
            (ServerError(code: "rate_limited", message: "x", status: 429, retryAfter: 30), ServerMessages.rateLimited),
            (ServerError(code: "too_many_jobs", message: "x", status: 429), ServerMessages.tooManyJobs),
            (ServerError(code: "server_busy", message: "x", status: 503), ServerMessages.serverBusy),
            (ServerError(code: "audio_too_long", message: "The audio is longer than 10 minutes.", status: 413), "The audio is longer than 10 minutes."),
        ]
        for (error, wording) in cases {
            let h = try Harness()
            h.service.refuseNextCreates(error)
            let m = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, text: "x")).id)
            #expect(m.status == .failed)
            #expect(m.error == wording)
            #expect(try h.row(m.id).understandJobId == nil)
            #expect(h.service.createdJobIds.isEmpty)
        }
    }

    @Test func aFailedJobShowsItsMessageAndIsAcknowledged() async throws {
        let h = try Harness()
        h.reasoning.script("understand", .fail(ProviderError("The model is overloaded right now. Please try again.", retryable: true)))
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, text: "x")).id)
        #expect(m.status == .failed)
        #expect(m.error == "The model is overloaded right now. Please try again.")
        #expect(try h.row(m.id).understandJobId == nil)
        #expect(h.service.acknowledged.count == 1)
        // Try again is a new job.
        try await h.pipeline.reunderstand(m.id)
        #expect(try await h.settled(m.id).status == .ready)
        #expect(h.service.createdJobIds.count == 2)
    }

    @Test func aFailedAutomaticRenderKeepsTheReading() async throws {
        let h = try Harness()
        h.service.refuseNextCreates()
        h.reasoning.script("render", .fail(ProviderError("Model API error 500")), .fail(ProviderError("Model API error 500")))
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun")).id)
        #expect(m.status == .ready)
        #expect(m.intent != nil)
        #expect(m.renders.isEmpty)
        #expect(m.error == PipelineMessages.automaticRenderFailed("Model API error 500"))
        let row = try h.row(m.id)
        #expect(row.pendingRenderJSON == nil)
        #expect(row.renderJobId == nil)
    }

    @Test func theRenderJobCarriesTheChosenVoiceAndTheAudioIsEncodedHere() async throws {
        let h = try Harness()
        try h.settings { $0.voice = "Kore" }
        let gemini = try await h.settled(
            try await h.create(CreateMessageInput(direction: .reply, text: "I had fun", wantAudio: true)).id)
        let render = try #require(gemini.renders.first)
        #expect(render.audioVoice == "Kore · Gemini")
        #expect(render.audioMediaId != nil)
        #expect(render.videoCardMediaId != nil)
        #expect(h.speech.calls.last?.voice == "Kore")
        #expect(h.mediaFiles().contains { $0.hasPrefix("audio/") && $0.hasSuffix(".m4a") })

        try h.db.voicePreferences.save(
            VoicePreferences(provider: .elevenLabs, elevenLabsVoiceId: "CwhRBWXzGAHq8TQ4Fs17", elevenLabsVoiceName: "Roger"))
        let eleven = try await h.settled(
            try await h.create(CreateMessageInput(direction: .reply, text: "Again", wantAudio: true)).id)
        #expect(eleven.renders.first?.audioVoice == "Roger · ElevenLabs")
        #expect(h.elevenLabsSpeech.calls.last?.voice == "CwhRBWXzGAHq8TQ4Fs17")
        let sent = h.service.createRequests.filter { $0.kind == .render }.map { $0.render?.speech }
        #expect(sent == [VoiceChoice(provider: .gemini, voiceId: "Kore"), VoiceChoice(provider: .elevenlabs, voiceId: "CwhRBWXzGAHq8TQ4Fs17")])

        // No audio wanted: no voice sent.
        let silent = try await h.settled(
            try await h.create(CreateMessageInput(direction: .reply, text: "Quiet", wantAudio: false)).id)
        #expect(silent.renders.first?.audioMediaId == nil)
        #expect(h.service.createRequests.last?.render?.speech == nil)
    }

    @Test func aVoiceTheServerRefusesStillWritesTheReply() async throws {
        let h = try Harness()
        try h.db.voicePreferences.save(VoicePreferences(provider: .elevenLabs, elevenLabsVoiceId: "GoneVoice000000000001"))
        let m = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "I had fun", wantAudio: true)).id)
        let render = try #require(m.renders.first)
        #expect(render.audioMediaId == nil)
        #expect(render.audioError == ServerMessages.voiceNotAllowed)
        #expect(m.error == nil)

        // ElevenLabs picked without a voice: the reply comes without audio and says why.
        try h.db.voicePreferences.save(VoicePreferences(provider: .elevenLabs))
        let none = try await h.settled(try await h.create(CreateMessageInput(direction: .reply, text: "Hi", wantAudio: true)).id)
        #expect(none.renders.first?.audioError == PipelineMessages.pickVoice)
    }

    @Test func theUnderstandJobCarriesThePersonAndHistory() async throws {
        let h = try Harness()
        let c = try h.contact(name: "Ploy", origin: "Chiang Mai")
        _ = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, contactId: c.id, text: "first")).id)
        let file = try h.inbox(copying: Fixtures.media("source.m4a"))
        _ = try await h.settled(try await h.create(CreateMessageInput(direction: .understand, contactId: c.id), file: file).id)
        let sent = try #require(h.service.createRequests.last?.understand)
        #expect(sent.contact == ContactProfile(name: "Ploy", lang: "th", gender: .female, relativeAge: .younger, relationship: "friend", origin: "Chiang Mai"))
        #expect(sent.history?.count == 1)
        #expect(sent.owner == OwnerProfile(lang: "en", gender: Settings.defaults.ownerGender))
        #expect(sent.audio?.mimeType == "audio/mp4")
        #expect((sent.audio?.data.count ?? 0) > 1000)
        #expect(sent.text == nil)
    }
}

/// The real client against the stub server: the full path, encrypted results included.
@Suite("Hosted pipeline against the stub server")
struct StubServerPipelineTests {
    func env(_ server: StubNuanServer, identity: InMemoryDeviceIdentityStore, paths: AppPaths, owner: String, role: ProcessRole = .app)
        throws -> AppEnvironment
    {
        try AppEnvironment.hosted(
            paths: paths, darwinName: nil, serverURL: server.baseURL, identity: identity, role: role, owner: owner,
            options: PipelineOptions(deferWhenOffline: role == .shareExtension, pollWait: 1), sessionConfiguration: server.configuration())
    }

    @Test func aReplyRunsUnderstandAndRenderWithSpeechThroughTheServer() async throws {
        let server = StubNuanServer()
        let env = try env(server, identity: InMemoryDeviceIdentityStore(), paths: .temporary(), owner: "app")
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .reply, text: "I miss you", wantAudio: true))
        await env.runner.settle(created.id)
        let m = try #require(try env.database.messages.get(created.id))
        #expect(m.status == .ready)
        #expect(m.intent == StubNuanServer.sampleIntent)
        let render = try #require(m.renders.first)
        #expect(render.text == "คิดถึงเหมือนกัน")
        #expect(render.audioVoice == "Achird · Gemini")
        #expect(render.audioMediaId != nil)
        #expect(server.acknowledged.count == 2)
        #expect(server.createBodies.map(\.kind) == [.understand, .render])
    }

    @Test func theShareExtensionSubmitsAndTheAppFinishesTheJobLater() async throws {
        let server = StubNuanServer()
        server.setOutcome { _ in .hold }
        let paths = AppPaths.temporary()
        let identity = InMemoryDeviceIdentityStore()
        let ext = try env(server, identity: identity, paths: paths, owner: "ext:share", role: .shareExtension)
        let created = try await ext.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "คิดถึงนะ"))
        try await waitUntil { server.jobs.count == 1 }
        // The sheet closes while the server works.
        await ext.runner.cancelAll()
        let jobId = try #require(try ext.database.messages.row(created.id)?.understandJobId)
        #expect(server.job(jobId)?.status == .running)
        server.finish(jobId)

        let app = try env(server, identity: identity, paths: paths, owner: "app")
        let report = try await app.pipeline.recover()
        #expect(report.reattached == [created.id])
        await app.runner.settle(created.id)
        let m = try #require(try app.database.messages.get(created.id))
        #expect(m.status == .ready)
        #expect(m.intent?.gist == "She misses you.")
        #expect(server.createBodies.count == 1)
        #expect(server.acknowledged == [jobId])
        #expect(server.deviceCount == 1)
    }

    @Test func aLostJobOnTheServerIsSentAgain() async throws {
        let server = StubNuanServer()
        server.setOutcome { _ in .hold }
        let env = try env(server, identity: InMemoryDeviceIdentityStore(), paths: .temporary(), owner: "app")
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "x"))
        try await waitUntil { server.jobs.count == 1 }
        let first = try #require(server.jobs.first?.id)
        server.setOutcome(StubNuanServer.defaultOutcome)
        server.markLost(first)
        await env.runner.settle(created.id)
        #expect(try env.database.messages.get(created.id)?.status == .ready)
        #expect(server.jobs.count == 2)
    }

    @Test func allowanceUsedUpIsSaidPlainly() async throws {
        let server = StubNuanServer()
        server.refuseNext("POST /v1/jobs", status: 402, code: "allowance_exhausted")
        let env = try env(server, identity: InMemoryDeviceIdentityStore(), paths: .temporary(), owner: "app")
        let created = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "x"))
        await env.runner.settle(created.id)
        let m = try #require(try env.database.messages.get(created.id))
        #expect(m.status == .failed)
        #expect(m.error == ServerMessages.allowanceUsed)
    }

    @Test func voiceSamplesAreDownloadedOnceAndCached() async throws {
        let server = StubNuanServer()
        let env = try env(server, identity: InMemoryDeviceIdentityStore(), paths: .temporary(), owner: "app")
        let catalog = try await env.service.voices()
        let kore = try #require(catalog.voices.first { $0.voiceId == "Kore" })
        async let a = env.pipeline.voiceSample(kore, lang: "th")
        async let b = env.pipeline.voiceSample(kore, lang: "th")
        let (u1, u2) = try await (a, b)
        #expect(u1 == u2)
        #expect(u1.lastPathComponent == "gemini-Kore-th.wav")
        _ = try await env.pipeline.voiceSample(kore, lang: "th")
        #expect(server.requests("GET /v1/voices/gemini/Kore/samples/th").count == 1)
        // A voice without a sample for the language says so, without asking the server.
        let own = try #require(catalog.voices.first { $0.granted })
        await #expect(throws: PipelineError(.notFound, ServerMessages.sampleMissing)) {
            _ = try await env.pipeline.voiceSample(own, lang: "th")
        }
    }
}
