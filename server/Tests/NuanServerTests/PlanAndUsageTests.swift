import Fluent
import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

@Suite struct PlanTests {
    /// 1000 text in, 200 out, 100 thought tokens on gemini-4-hydrogen.
    static let understandCost = (1000 * 1.5 + 300 * 7.5) / 1_000_000

    @Test func aStandardDeviceStopsWhenItsAllowanceIsUsed() async throws {
        var config = ServerConfig()
        config.plans.standardAllowanceUSD = Self.understandCost * 2 + 0.0001
        config.plans.estimateUSD = ["understand": 0.0005, "render": 0.001]
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            #expect(try await s.run(d, Samples.understand()).status == .succeeded)
            #expect(try await s.run(d, Samples.understand()).status == .succeeded)
            let refused = try await s.create(d, Samples.understand())
            #expect(refused.status == .paymentRequired)
            #expect(s.errorCode(refused) == "allowance_exhausted")
            let me = try s.decode(MeResponse.self, try await s.send(.GET, "/v1/me", headers: d.headers))
            #expect(abs((me.allowance?.spentUSD ?? 0) - Self.understandCost * 2) < 1e-12)

            // Unlimited devices are never checked.
            try await s.setPlan(d, .unlimited)
            #expect(try await s.run(d, Samples.understand()).status == .succeeded)
            let unlimited = try s.decode(MeResponse.self, try await s.send(.GET, "/v1/me", headers: d.headers))
            #expect(unlimited.allowance == nil)
        }
    }

    @Test func runningJobsHoldTheirEstimate() async throws {
        var config = ServerConfig()
        config.plans.standardAllowanceUSD = 0.025
        config.plans.estimateUSD = ["understand": 0.01, "render": 0.01]
        let reasoning = StubReasoning()
        reasoning.hold()
        try await TestServer.with(config: config, reasoning: reasoning) { s in
            let d = try await s.signIn()
            #expect(try await s.create(d, Samples.understand()).status == .accepted)
            #expect(try await s.create(d, Samples.understand()).status == .accepted)
            #expect(s.errorCode(try await s.create(d, Samples.understand())) == "allowance_exhausted")
            reasoning.release()
        }
    }

    @Test func theMonthlyAllowanceStartsAgainNextMonth() async throws {
        var config = ServerConfig()
        config.plans.standardAllowanceUSD = Self.understandCost * 0.9
        config.plans.estimateUSD = ["understand": 0, "render": 0]
        try await TestServer.with(config: config) { s in
            let d = try await s.signIn()
            // The stub stamps its calls 2026-09-21, the test clock's date.
            #expect(try await s.run(d, Samples.understand()).status == .succeeded)
            #expect(s.errorCode(try await s.create(d, Samples.understand())) == "allowance_exhausted")
            s.clock.advance(15 * 86_400)  // October
            var again = d
            again.token = try await s.session(d)
            #expect(try await s.create(again, Samples.understand()).status == .accepted)
        }
    }
}

@Suite struct UsageTests {
    @Test func everyProviderCallIsLoggedWithItsCost() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            _ = try await s.run(d, Samples.render(speech: VoiceChoice(provider: .elevenlabs, voiceId: "CwhRBWXzGAHq8TQ4Fs17")))
            let calls = try await UsageCallRecord.query(on: s.app.db).all()
            #expect(Set(calls.map(\.stage)) == ["render", "back-translation", "drift-check", "speech"])
            #expect(calls.allSatisfy { $0.deviceID == d.id && $0.jobKind == "render" && $0.priced })
            let render = try #require(calls.first { $0.stage == "render" })
            #expect(render.provider == "gemini")
            #expect(render.model == "gemini-4-hydrogen")
            #expect(render.thinkingLevel == "low")
            #expect(render.inputTextTokens == 1000)
            #expect(render.outputTextTokens == 200)
            #expect(render.thoughtTokens == 100)
            #expect(render.attempts == 1)
            #expect(render.outcome == "success")
            #expect(abs(render.costUSD - PlanTests.understandCost) < 1e-12)
            let speech = try #require(calls.first { $0.stage == "speech" })
            #expect(speech.provider == "elevenlabs")
            #expect(speech.characters == 500)
            #expect(abs(speech.costUSD - 0.04) < 1e-12)

            let job = try #require(try await JobRecord.query(on: s.app.db).first())
            #expect(job.providerCalls == 4)
            #expect(abs(job.costUSD - calls.reduce(0) { $0 + $1.costUSD }) < 1e-12)
        }
    }

    @Test func aFailedCallIsLoggedWithItsCode() async throws {
        let reasoning = StubReasoning(["understand": ["FAIL"]])
        try await TestServer.with(reasoning: reasoning) { s in
            let d = try await s.signIn()
            _ = try await s.run(d, Samples.understand())
            let call = try #require(try await UsageCallRecord.query(on: s.app.db).first())
            #expect(call.outcome == "failure")
            #expect(call.errorCode == "http_500")
        }
    }

    @Test func pricesFollowTheirEffectiveDates() throws {
        let table = PriceTable(PriceEntry.defaults)
        func tts(_ day: String) -> ProviderCallUsage {
            ProviderCallUsage(
                provider: "gemini", label: "speech", model: "gemini-3.8-flash-tts", inputTextTokens: 1_000_000,
                outputAudioTokens: 1_000_000, milliseconds: 1, attempts: 1, outcome: .success, startedAt: PriceEntry.day(day)!)
        }
        #expect(table.cost(of: tts("2026-12-31")) == 9.5)
        #expect(table.cost(of: tts("2027-01-01")) == 19.0)
        let neon = ProviderCallUsage(
            provider: "gemini", label: "render", model: "gemini-4-neon", inputTextTokens: 1_000_000, inputAudioTokens: 1_000_000,
            outputTextTokens: 1_000_000, thoughtTokens: 1_000_000, milliseconds: 1, attempts: 1, outcome: .success,
            startedAt: PriceEntry.day("2026-06-01")!)
        #expect(abs(table.cost(of: neon)! - (3 + 3 + 15 + 15)) < 1e-9)
        let turbo = ProviderCallUsage(
            provider: "elevenlabs", label: "speech", model: "eleven_v4_turbo", characters: 2000, milliseconds: 1, attempts: 1,
            outcome: .success, startedAt: PriceEntry.day("2026-06-01")!)
        #expect(table.cost(of: turbo) == 0.08)
        let unknown = ProviderCallUsage(
            provider: "gemini", label: "render", model: "nope", milliseconds: 1, attempts: 1, outcome: .success, startedAt: Date())
        #expect(table.cost(of: unknown) == nil)
        #expect(table.price(provider: "gemini", model: "gemini-4-neon", at: PriceEntry.day("2025-12-31")!) == nil)
    }

    @Test func theReportAveragesPerKindAndDevice() async throws {
        try await TestServer.with { s in
            let a = try await s.signIn()
            let b = try await s.signIn()
            _ = try await s.run(a, Samples.understand())
            _ = try await s.run(a, Samples.understand())
            _ = try await s.run(b, Samples.render())
            let report = try await UsageReport.build(on: s.app.db)
            #expect(report.byKind["understand"]?.jobs == 2)
            #expect(abs((report.byKind["understand"]?.averageUSD ?? 0) - PlanTests.understandCost) < 1e-12)
            #expect(abs((report.byKind["render"]?.totalUSD ?? 0) - PlanTests.understandCost * 3) < 1e-12)
            #expect(report.overall.jobs == 3)
            #expect(report.byDevice[try #require(a.id)]?["understand"]?.jobs == 2)
            #expect(report.byDevice[try #require(b.id)]?["render"]?.jobs == 1)
            #expect(report.byStage["drift-check"]?.calls == 1)
            let onlyB = try await UsageReport.build(on: s.app.db, device: b.id)
            #expect(onlyB.overall.jobs == 1)
        }
    }

    @Test func theDefaultConfigFileMatchesTheBuiltInDefaults() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "config/server.json")
        let config = try ServerConfig.load(url)
        #expect(config == ServerConfig())
        #expect(config.problems().isEmpty)
        let voices = try VoiceCatalog.load(url.deletingLastPathComponent().appending(path: "voices.json"))
        #expect(voices.problems().isEmpty)
        #expect(voices.voices.contains { $0.provider == .elevenlabs })
        #expect(voices.voices.filter { $0.provider == .gemini }.allSatisfy { Voices.isKnown($0.id) })
    }

    @Test func configProblemsAreReported() {
        var config = ServerConfig()
        config.thinking.render = "lots"
        config.models.reasoning = "unpriced-model"
        config.elevenLabsHistory = "forget"
        let problems = config.problems()
        #expect(problems.count == 3)
    }
}
