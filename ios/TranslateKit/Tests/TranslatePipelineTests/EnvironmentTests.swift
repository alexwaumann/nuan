import Foundation
import Testing
import TranslateCore
import TranslateStore
import TranslateTestSupport
@testable import TranslatePipeline

/// The production wiring with a stubbed server (no real requests).
@Suite("AppEnvironment wiring")
struct EnvironmentTests {
    @Test func hostedGraphSignsInAndRunsJobsOnTheServer() async throws {
        let server = StubNuanServer()
        let identity = InMemoryDeviceIdentityStore()
        let env = try AppEnvironment.hosted(
            paths: .temporary(), darwinName: nil, serverURL: server.baseURL, identity: identity, role: .app,
            sessionConfiguration: server.configuration())
        #expect(env.owner == "app")
        #expect(!env.usesFakeProviders)
        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "สวัสดี"))
        await env.runner.settle(m.id)
        let message = try #require(try env.database.messages.get(m.id))
        #expect(message.status == .ready, "\(message.error ?? "")")
        #expect(server.requestLog.prefix(5).map { $0.components(separatedBy: "?")[0] } == [
            "POST /v1/challenges", "POST /v1/devices", "POST /v1/challenges", "POST /v1/sessions", "POST /v1/jobs",
        ])
        let sent = try #require(server.createBodies.first?.understand)
        #expect(sent.text == "สวัสดี")
        #expect(sent.sourceLang == "th")
        #expect(sent.targetLang == "en")
        #expect(try await env.service.deviceId() == identity.load()?.deviceId)
    }

    @Test func theShareExtensionRoleDefersWhenTheServerIsUnreachable() async throws {
        let server = StubNuanServer()
        server.offline = true
        let env = try AppEnvironment.hosted(
            paths: .temporary(), darwinName: nil, serverURL: server.baseURL, identity: InMemoryDeviceIdentityStore(),
            role: .shareExtension, sessionConfiguration: server.configuration())
        #expect(env.owner.hasPrefix("ext:"))
        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "สวัสดี"))
        #expect(await env.runner.settle(m.id) == .deferred(ServerMessages.unreachable))
        #expect(try env.database.messages.row(m.id)?.status == .understanding)
    }

    @Test func fakeEnvironmentIsSelfContained() async throws {
        let env = try AppEnvironment.fake(inMemoryDatabase: true)
        #expect(env.usesFakeProviders)
        #expect(try await env.service.deviceId() == LocalNuanService.fakeDeviceId)
        #expect(try await env.service.status().plan == "standard")
        let catalog = try await env.service.voices()
        #expect(catalog.voices.contains { $0.provider == .elevenlabs && $0.granted })
        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .reply, text: "I had fun"))
        await env.runner.settle(m.id)
        #expect(try env.database.messages.get(m.id)?.renders.count == 1)
    }
}
