import Foundation
import Testing
import TranslateCore
import TranslateGemini
import TranslateStore
@testable import TranslatePipeline

/// The production wiring with a stubbed network (no real requests).
@Suite("AppEnvironment wiring")
struct EnvironmentTests {
    @Test func liveGraphUsesModelOverridesTheKeyStoreAndTheTmpFolder() async throws {
        let paths = AppPaths.temporary()
        let stub = GeminiStub(tmpDir: paths.tmp)
        let env = try AppEnvironment.live(
            paths: paths, darwinName: nil, keyStore: InMemoryKeyStore(key: stub.key), role: .app,
            sessionConfiguration: stub.configuration)
        #expect(env.owner == "app")
        #expect(!env.usesFakeProviders)
        #expect(env.currentModels() == GeminiModels.defaults)
        try env.database.modelOverrides.save(ModelOverrides(reasoning: "  my-reasoning-model ", tts: ""))
        #expect(env.currentModels() == GeminiModels(reasoning: "my-reasoning-model"))

        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "สวัสดี"))
        await env.runner.settle(m.id)
        let message = try #require(try env.database.messages.get(m.id))
        #expect(message.status == .ready, "\(message.error ?? "")")
        #expect(message.intent?.gist == "She misses you too.")

        let request = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(request.url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions")
        #expect(request.apiKey == stub.key)
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["model"] as? String == "my-reasoning-model")
        #expect(body["store"] as? Bool == false)
        // The request body was staged in the container's Tmp folder, then removed.
        #expect(request.stagedInTmp.count == 1)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: paths.tmp.path))?.isEmpty == true)
    }

    @Test func missingKeySurfacesWithTheRightWordingAndNoRequest() async throws {
        let stub = GeminiStub()
        let env = try AppEnvironment.live(
            paths: .temporary(), darwinName: nil, keyStore: InMemoryKeyStore(key: nil), role: .shareExtension,
            sessionConfiguration: stub.configuration)
        #expect(env.owner.hasPrefix("ext:"))
        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .understand, text: "สวัสดี"))
        #expect(await env.runner.settle(m.id) == .failed("Add your Gemini API key in Settings first."))
        let message = try #require(try env.database.messages.get(m.id))
        #expect(message.status == .failed)
        #expect(message.error == GeminiMessages.missingKey)
        #expect(GeminiErrorKind(ProviderError(message.error!)) == .missingKey)
        #expect(stub.requests.isEmpty)
    }

    @Test func fakeEnvironmentIsSelfContained() async throws {
        let env = try AppEnvironment.fake(inMemoryDatabase: true)
        #expect(env.usesFakeProviders)
        #expect(try env.keyStore.readKey() == "fake-gemini-key")
        #expect(await env.validateKey("abc") == .valid)
        #expect(await env.validateKey(" ") == .invalidKey)
        let m = try await env.pipeline.createMessage(CreateMessageInput(direction: .reply, text: "I had fun"))
        await env.runner.settle(m.id)
        #expect(try env.database.messages.get(m.id)?.renders.count == 1)
    }

    @Test func modelsMergeOverDefaults() {
        #expect(AppEnvironment.models(from: .none) == .defaults)
        let merged = AppEnvironment.models(from: ModelOverrides(reasoningSmart: "smart-x", tts: "tts-y"))
        #expect(merged == GeminiModels(reasoning: GeminiModels.defaultReasoning, reasoningSmart: "smart-x", tts: "tts-y"))
    }
}

// MARK: - Network stub

/// Answers Interactions API calls with a valid intent and records them; looked up by API key so
/// tests run in parallel.
final class GeminiStub: @unchecked Sendable {
    struct Recorded {
        var url: URL
        var apiKey: String?
        var body: Data
        var stagedInTmp: [String]
    }

    let key = "stub-key-\(UUID().uuidString)"
    /// The container's Tmp folder, where the client should stage request bodies.
    let tmpDir: URL?
    private let lock = NSLock()
    private var recorded: [Recorded] = []

    init(tmpDir: URL? = nil) {
        self.tmpDir = tmpDir
        GeminiStubProtocol.register(self)
    }

    var requests: [Recorded] { lock.withLock { recorded } }

    var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [GeminiStubProtocol.self]
        return c
    }

    func handle(_ r: Recorded) -> Data {
        lock.withLock { recorded.append(r) }
        let intent = FakeReasoning.sampleIntentJSON(
            for: StructuredRequest(system: "", prompt: "", schemaJSON: Data(), label: "understand"), suggestedTone: nil)
        let response: [String: Any] = [
            "status": "completed",
            "steps": [["type": "model_output", "content": [["type": "text", "text": String(decoding: intent, as: UTF8.self)]]]],
        ]
        return try! JSONSerialization.data(withJSONObject: response)
    }
}

final class GeminiStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: GeminiStub] = [:]

    static func register(_ stub: GeminiStub) { lock.withLock { stubs[stub.key] = stub } }
    static func stub(for key: String?) -> GeminiStub? { lock.withLock { key.flatMap { stubs[$0] } } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "x-goog-api-key")
        guard let stub = Self.stub(for: key) else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        // Where the client staged the body: the container's Tmp folder.
        let staged = stub.tmpDir.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }?
            .filter { $0.hasPrefix("gemini-request-") } ?? []
        let data = stub.handle(.init(url: request.url!, apiKey: key, body: body, stagedInTmp: staged))
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
