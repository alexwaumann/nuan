import Fluent
import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

@Suite struct JobTests {
    @Test func understandRunsInTheBackgroundAndReturnsAnEncryptedIntent() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            let view = try await s.run(d, job)
            #expect(view.status == .succeeded)
            #expect(view.id == job.id.lowercased())
            #expect(view.expiresAt == view.finishedAt.map { $0.addingTimeInterval(24 * 3600) })
            let result = try d.open(view)
            #expect(result.kind == "understand")
            #expect(result.intent?.gist == Samples.intent.gist)

            // The prompt was built on the server from the structured inputs, at the configured level.
            let call = try #require(s.reasoning.calls.first)
            #expect(call.label == "understand")
            #expect(call.effort == .low)
            #expect(call.prompt.contains("MARKER-INPUT"))
            #expect(call.prompt.contains("MARKER-CONTACT Ploy"))
            #expect(call.prompt.contains("OWNER: \"สวัสดี\" (meaning: hello)"), "a reply's history line shows what was sent")
        }
    }

    @Test func anotherDeviceCannotSeeOrOpenTheJob() async throws {
        try await TestServer.with { s in
            let a = try await s.signIn()
            let b = try await s.signIn()
            let job = Samples.understand()
            let view = try await s.run(a, job)
            #expect(try await s.send(.GET, "/v1/jobs/\(job.id)", headers: b.headers).status == .notFound)
            #expect(throws: (any Error).self) { _ = try b.open(view) }
        }
    }

    @Test func resubmittingTheSameIdNeverCreatesASecondJobOrCharge() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            _ = try await s.run(d, job)
            let again = try await s.create(d, job)
            #expect(again.status == .ok)
            #expect(try s.decode(JobView.self, again).status == .succeeded)
            // Same id, different content: still the first job.
            var changed = Samples.understand(UUID(uuidString: job.id)!, text: "different")
            changed.id = job.id.lowercased()
            #expect(try await s.create(d, changed).status == .ok)
            await s.ctx.runner.drain()
            #expect(try await JobRecord.query(on: s.app.db).count() == 1)
            #expect(try await UsageCallRecord.query(on: s.app.db).count() == 1)
            #expect(s.reasoning.calls.count == 1)
        }
    }

    @Test func concurrentDuplicateSubmissionsMakeOneJob() async throws {
        let reasoning = StubReasoning()
        reasoning.hold()
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            let statuses = try await withThrowingTaskGroup(of: HTTPStatus.self) { group in
                for _ in 0..<3 { group.addTask { try await s.create(d, job).status } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(statuses.filter { $0 == .accepted }.count == 1)
            #expect(statuses.filter { $0 == .ok }.count == 2)
            reasoning.release()
            await s.ctx.runner.drain()
            #expect(try await JobRecord.query(on: s.app.db).count() == 1)
            #expect(reasoning.calls.count == 1)
        }
    }

    @Test func acknowledgingDeletesTheResult() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            _ = try await s.run(d, job)
            let ack = try await s.send(.POST, "/v1/jobs/\(job.id)/ack", headers: d.headers)
            #expect(ack.status == .noContent)
            let view = try await s.poll(d, job.id, wait: 0)
            #expect(view.status == .acknowledged)
            #expect(view.result == nil)
            let row = try #require(try await JobRecord.query(on: s.app.db).first())
            #expect(row.resultCiphertext == nil && row.resultEncapsulatedKey == nil)
            // Acknowledging again is fine.
            #expect(try await s.send(.POST, "/v1/jobs/\(job.id)/ack", headers: d.headers).status == .noContent)
        }
    }

    @Test func unacknowledgedResultsExpire() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            _ = try await s.run(d, job)
            s.clock.advance(23 * 3600)
            #expect(try await JobService.sweep(on: s.app.db, now: s.clock.date, log: s.ctx.log) == 0)
            var later = d
            later.token = try await s.session(d)
            #expect(try await s.poll(later, job.id, wait: 0).status == .succeeded)
            s.clock.advance(2 * 3600)
            #expect(try await JobService.sweep(on: s.app.db, now: s.clock.date, log: s.ctx.log) == 1)
            later.token = try await s.session(d)
            let view = try await s.poll(later, job.id, wait: 0)
            #expect(view.status == .expired)
            #expect(view.result == nil)
            let row = try #require(try await JobRecord.query(on: s.app.db).first())
            #expect(row.resultCiphertext == nil)
        }
    }

    @Test func theResultLifetimeIsConfigurable() async throws {
        var config = ServerConfig()
        config.resultTTLHours = 1
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            let view = try await s.run(d, Samples.understand())
            #expect(view.expiresAt == view.finishedAt.map { $0.addingTimeInterval(3600) })
        }
    }

    @Test func aJobRunningWhenTheServerStopsIsLost() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nuan-lost-\(UUID().uuidString).sqlite").path
        let reasoning = StubReasoning()
        reasoning.hold()
        let first = try await TestServer.make(sqliteFile: file, reasoning: reasoning)
        let d = try await first.signIn()
        let job = Samples.understand()
        #expect(try await first.create(d, job).status == .accepted)
        #expect(try await first.poll(d, job.id, wait: 0).status == .running)
        try await first.shutdown()  // cancels the running job

        let second = try await TestServer.make(sqliteFile: file)
        var again = d
        again.token = try await second.session(d)  // boots: marks the job lost
        let view = try await second.poll(again, job.id, wait: 0)
        #expect(view.status == .lost)
        #expect(view.errorCode == "server_restarted")
        #expect(view.result == nil)
        // The phone resubmits with a new id.
        let retry = try await second.run(again, Samples.understand())
        #expect(retry.status == .succeeded)
        try await second.shutdown()
    }

    @Test func aFailedJobCarriesTheErrorEncrypted() async throws {
        let reasoning = StubReasoning(["understand": [#"{"nope":true}"#]])
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let view = try await s.run(d, Samples.understand())
            #expect(view.status == .failed)
            #expect(view.errorCode == "invalid_output")
            let result = try d.open(view)
            #expect(result.kind == "error")
            #expect(result.error?.code == "invalid_output")
            #expect(result.error?.message.hasPrefix("The model returned an invalid understand result twice") == true)
            #expect(reasoning.calls.count == 2, "one corrective retry")
        }
    }

    @Test func aProviderOutageIsReportedAsUnavailable() async throws {
        let reasoning = StubReasoning(["understand": ["FAIL"]])
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let view = try await s.run(d, Samples.understand())
            #expect(view.errorCode == "provider_unavailable")
        }
    }

    @Test func renderWithSpeechReturnsTextAndAudio() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let view = try await s.run(d, Samples.render(speech: VoiceChoice(provider: .gemini, voiceId: "Kore")))
            #expect(view.status == .succeeded)
            let result = try d.open(view)
            let render = try #require(result.render)
            #expect(render.text == "MARKER-RENDER วันนี้สนุกมาก")
            #expect(render.tone == .warm)
            #expect(render.toneAuto)
            #expect(render.backTranslation == "MARKER-BACK is what it says")
            #expect(render.voice?.label == "Kore · Gemini")
            #expect(render.audioError == nil)
            #expect(result.audio?.mimeType == "audio/wav")
            #expect(result.audio?.seconds == 1)
            #expect(s.gemini.calls.first?.voice == "Kore")
            #expect(s.gemini.calls.first?.lang == "th")
            #expect(Set(s.reasoning.calls.map(\.label)) == ["render", "back-translation", "drift-check"])
            #expect(s.reasoning.calls.allSatisfy { $0.effort == .low })
        }
    }

    @Test func renderWithoutSpeechHasNoAudio() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let result = try d.open(try await s.run(d, Samples.render()))
            #expect(result.audio == nil)
            #expect(result.render?.voice == nil)
            #expect(s.gemini.calls.isEmpty && s.elevenLabs.calls.isEmpty)
        }
    }

    @Test func aRenderOfAnInvalidIntentIsRefused() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            var intent = Samples.intent
            intent.emotion.intensity = 9
            let res = try await s.create(d, Samples.render(intent: intent))
            #expect(res.status == .badRequest)
            #expect(s.errorCode(res) == "invalid_intent")
        }
    }

    @Test func thinkingLevelsComeFromTheConfiguration() async throws {
        var config = ServerConfig()
        config.thinking.understand = "default"
        config.thinking.render = "high"
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            _ = try await s.run(d, Samples.understand())
            _ = try await s.run(d, Samples.render())
            #expect(s.reasoning.calls.first { $0.label == "understand" }?.effort == nil)
            #expect(s.reasoning.calls.first { $0.label == "render" }?.effort == .high)
            #expect(s.reasoning.calls.first { $0.label == "drift-check" }?.effort == .low)
        }
    }

    @Test func badInputsAreRefusedWithCodes() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            var notUUID = Samples.understand()
            notUUID.id = "job-1"
            #expect(s.errorCode(try await s.create(d, notUUID)) == "invalid_request")

            let empty = Samples.understand(text: "   ")
            #expect(s.errorCode(try await s.create(d, empty)) == "invalid_request")

            var lang = Samples.understand()
            lang.understand?.sourceLang = "fr"
            #expect(s.errorCode(try await s.create(d, lang)) == "unsupported_language")

            var long = Samples.understand()
            long.understand?.text = String(repeating: "a", count: 5001)
            #expect(s.errorCode(try await s.create(d, long)) == "invalid_request")

            var history = Samples.understand()
            history.understand?.history = Array(repeating: HistoryEntry(direction: .understand, said: "x"), count: 7)
            #expect(s.errorCode(try await s.create(d, history)) == "invalid_request")

            var mismatched = Samples.understand()
            mismatched.kind = .render
            #expect(s.errorCode(try await s.create(d, mismatched)) == "invalid_request")

            let garbage = try await s.send(.POST, "/v1/jobs", headers: d.headers, json: ["id": 1])
            #expect(garbage.status == .badRequest)

            #expect(try await JobRecord.query(on: s.app.db).count() == 0)
        }
    }

    @Test func audioIsCheckedForFormatSizeAndLength() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let ok = try await s.run(d, Samples.understand(text: nil, audio: AudioUpload(mimeType: "audio/wav", data: Samples.wav(seconds: 2, marker: nil))))
            #expect(ok.status == .succeeded)
            let sent = try #require(s.reasoning.calls.first?.audio)
            #expect(sent.inlineData?.count == Samples.wav(seconds: 2, marker: nil).count)
            #expect(sent.mimeType == "audio/wav")

            // An Ogg Opus file whose last granule says 601 s.
            var head = Array("OpusHead".utf8) + [1, 1, 0, 0] + [UInt8](repeating: 0, count: 9)
            head[10] = 0
            let ogg = AudioProbeTests.oggPage(granule: 0, payload: head) + AudioProbeTests.oggPage(granule: 48_000 * 601, payload: [1])
            let tooLong = Samples.understand(audio: AudioUpload(mimeType: "audio/ogg", data: Data(ogg)))
            #expect(s.errorCode(try await s.create(d, tooLong)) == "audio_too_long")
            let short = AudioProbeTests.oggPage(granule: 0, payload: head) + AudioProbeTests.oggPage(granule: 48_000 * 5, payload: [1])
            #expect(try await s.create(d, Samples.understand(audio: AudioUpload(mimeType: "audio/ogg", data: Data(short)))).status == .accepted)

            let mp3 = Samples.understand(audio: AudioUpload(mimeType: "audio/mpeg", data: Data(count: 100)))
            #expect(s.errorCode(try await s.create(d, mp3)) == "unsupported_audio")

            let junk = Samples.understand(audio: AudioUpload(mimeType: "audio/mp4", data: Data(count: 100)))
            #expect(s.errorCode(try await s.create(d, junk)) == "audio_unreadable")
        }
    }

    @Test func oversizedRequestsAreRefused() async throws {
        var config = ServerConfig()
        config.limits.maxJobRequestBytes = 100_000
        // Through a real HTTP server: the body limit is enforced while the body streams in.
        try await TestServer.with(config: config, method: .running(port: 0)) { s in
            let d = try await s.signIn()
            let big = Samples.understand(audio: AudioUpload(mimeType: "audio/wav", data: Samples.wav(seconds: 3, marker: nil)))
            let res = try await s.create(d, big)
            #expect(res.status == .payloadTooLarge)
            #expect(s.errorCode(res) == "request_too_large")
        }
    }

    @Test func atMostThreeJobsRunAtOncePerDevice() async throws {
        let reasoning = StubReasoning()
        reasoning.hold()
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let other = try await s.signIn()
            for _ in 0..<3 { #expect(try await s.create(d, Samples.understand()).status == .accepted) }
            let fourth = try await s.create(d, Samples.understand())
            #expect(fourth.status == .tooManyRequests)
            #expect(s.errorCode(fourth) == "too_many_jobs")
            #expect(try await s.create(other, Samples.understand()).status == .accepted, "other devices are not affected")
            reasoning.release()
            await s.ctx.runner.drain()
            #expect(try await s.create(d, Samples.understand()).status == .accepted)
        }
    }

    @Test func jobCreationIsRateLimited() async throws {
        var config = ServerConfig()
        config.limits.jobsPerMinute = 2
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            _ = try await s.run(d, Samples.understand())
            _ = try await s.run(d, Samples.understand())
            let third = try await s.create(d, Samples.understand())
            #expect(s.errorCode(third) == "rate_limited")
        }
    }

    @Test func longPollReturnsWhenTheJobFinishes() async throws {
        let reasoning = StubReasoning()
        reasoning.hold()
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            #expect(try await s.create(d, job).status == .accepted)
            // A short wait times out with the job still running.
            #expect(try await s.poll(d, job.id, wait: 1).status == .running)
            async let view = s.poll(d, job.id, wait: 20)
            while reasoning.waiting == 0 { try await Task.sleep(for: .milliseconds(10)) }
            reasoning.release()
            #expect(try await view.status == .succeeded)
        }
    }

    @Test func acknowledgingARunningJobIsAConflict() async throws {
        let reasoning = StubReasoning()
        reasoning.hold()
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            let job = Samples.understand()
            #expect(try await s.create(d, job).status == .accepted)
            let res = try await s.send(.POST, "/v1/jobs/\(job.id)/ack", headers: d.headers)
            #expect(s.errorCode(res) == "job_running")
            reasoning.release()
        }
    }
}
