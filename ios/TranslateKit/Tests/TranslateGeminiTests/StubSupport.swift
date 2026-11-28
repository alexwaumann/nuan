import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini

/// What the stub saw for one request.
struct RecordedRequest: Sendable {
    var method: String
    var url: URL
    var headers: [String: String]
    /// The body as read from `httpBodyStream` (upload tasks stream their file).
    var body: Data
    /// Whether the request carried an in-memory `httpBody` (it must not: bodies come from a file).
    var hadInMemoryBody: Bool
    /// Request files staged in the client's temp directory at the moment the request arrived.
    var stagedFiles: [URL: Data]

    func json() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}

/// What the stub answers.
enum StubReply: Sendable {
    case http(Int, headers: [String: String] = [:], body: Data)
    case error(URLError.Code)
    /// Answer after a delay (for the overall-deadline test).
    case delayed(Duration, StubReplyBox)

    static func json(_ status: Int = 200, _ object: Any, headers: [String: String] = [:]) -> StubReply {
        .http(status, headers: headers, body: try! JSONSerialization.data(withJSONObject: object))
    }
}

final class StubReplyBox: Sendable {
    let reply: StubReply
    init(_ reply: StubReply) { self.reply = reply }
}

/// One test's stub, looked up by the API key it sends, so tests can run in parallel.
/// The registry keeps stubs alive for the whole run (they are tiny); temp directories are left empty.
final class Stub: @unchecked Sendable {
    let key: String
    let tempDir: URL
    private let lock = NSLock()
    private var _requests: [RecordedRequest] = []
    private var _replies: [StubReply]
    private var _sleeps: [Duration] = []

    init(replies: [StubReply]) {
        key = "test-key-\(UUID().uuidString)"
        tempDir = FileManager.default.temporaryDirectory.appending(path: "gemini-tests-\(UUID().uuidString)")
        _replies = replies
        StubRegistry.shared.register(self)
    }

    var requests: [RecordedRequest] { lock.withLock { _requests } }
    var sleeps: [Duration] { lock.withLock { _sleeps } }

    func setReplies(_ replies: [StubReply]) { lock.withLock { _replies = replies } }

    func recordSleep(_ d: Duration) { lock.withLock { _sleeps.append(d) } }

    /// Records the request and returns the next reply (the last one repeats).
    func handle(_ request: RecordedRequest) -> StubReply {
        lock.withLock {
            _requests.append(request)
            return _replies.count > 1 ? _replies.removeFirst() : _replies[0]
        }
    }

    func makeClient(key: String? = nil, retryDelays: [Duration] = GeminiClient.defaultRetryDelays) -> GeminiClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let k = key ?? self.key
        return GeminiClient(
            configuration: config,
            temporaryDirectory: tempDir,
            retryDelays: retryDelays,
            sleep: { [weak self] d in self?.recordSleep(d) },
            apiKey: { k }
        )
    }

    func stagedFiles() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)) ?? []
    }
}

final class StubRegistry: @unchecked Sendable {
    static let shared = StubRegistry()
    private let lock = NSLock()
    private var stubs: [String: Stub] = [:]

    func register(_ stub: Stub) { lock.withLock { stubs[stub.key] = stub } }
    func stub(for key: String?) -> Stub? { lock.withLock { key.flatMap { stubs[$0] } } }
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    private let stopped = NSLock()
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "x-goog-api-key")
        guard let stub = StubRegistry.shared.stub(for: key) else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            body = Self.readAll(stream)
        }
        var staged: [URL: Data] = [:]
        for url in stub.stagedFiles() { staged[url] = try? Data(contentsOf: url) }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: body,
            hadInMemoryBody: request.httpBody != nil,
            stagedFiles: staged
        )
        deliver(stub.handle(recorded))
    }

    private func deliver(_ reply: StubReply) {
        if lockedIsStopped { return }
        switch reply {
        case .http(let status, let headers, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .error(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .delayed(let delay, let box):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay.inSeconds) { [self] in deliver(box.reply) }
        }
    }

    private var lockedIsStopped: Bool { stopped.withLock { isStopped } }

    override func stopLoading() { stopped.withLock { isStopped = true } }

    static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

extension Duration {
    var inSeconds: Double {
        let (s, atto) = components
        return Double(s) + Double(atto) / 1e18
    }
}

// MARK: Response builders

enum Replies {
    static func text(_ text: String, status: String = "completed") -> StubReply {
        .json(200, [
            "status": status,
            "steps": [
                ["type": "thought", "content": [["type": "text", "text": "ignored"]]],
                ["type": "model_output", "content": [["type": "text", "text": text]]],
            ],
        ])
    }

    static func audio(_ data: Data, mimeType: String?) -> StubReply {
        var part: [String: Any] = ["type": "audio", "data": data.base64EncodedString()]
        if let mimeType { part["mime_type"] = mimeType }
        return .json(200, ["status": "completed", "steps": [["type": "model_output", "content": [part]]]])
    }

    static func googleError(_ status: Int, _ statusName: String, _ message: String, reason: String? = nil,
                            headers: [String: String] = [:]) -> StubReply {
        var error: [String: Any] = ["code": status, "message": message, "status": statusName]
        if let reason { error["details"] = [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": reason]] }
        return .json(status, ["error": error], headers: headers)
    }

    static let failedStatus = StubReply.json(200, ["status": "failed", "errors": [["code": "internal", "message": "boom"]]])
}

let smallSchema = Data(#"{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}"#.utf8)

func textRequest(_ label: String = "understand", smart: Bool = false, effort: ReasoningEffort? = nil,
                 audio: AudioInput? = nil, schema: Data = smallSchema, prompt: String = "Hola") -> StructuredRequest {
    StructuredRequest(system: "You are careful.", prompt: prompt, audio: audio, schemaJSON: schema,
                      smart: smart, effort: effort, label: label)
}

func expectProviderError(_ message: String, retryable: Bool? = nil, sourceLocation: SourceLocation = #_sourceLocation,
                         _ body: () async throws -> Void) async {
    do {
        try await body()
        Issue.record("expected ProviderError \"\(message)\"", sourceLocation: sourceLocation)
    } catch let error as ProviderError {
        #expect(error.message == message, sourceLocation: sourceLocation)
        if let retryable { #expect(error.retryable == retryable, sourceLocation: sourceLocation) }
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

func caughtError(_ body: () async throws -> Void) async -> ProviderError? {
    do { try await body(); return nil } catch { return error as? ProviderError }
}
