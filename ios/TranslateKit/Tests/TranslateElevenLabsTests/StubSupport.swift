import Foundation
import Testing
import TranslateCore
@testable import TranslateElevenLabs

/// What the stub saw for one request.
struct RecordedRequest: Sendable {
    var method: String
    var url: URL
    var headers: [String: String]
    var body: Data

    func json() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    func query(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }
}

enum StubReply: Sendable {
    case http(Int, headers: [String: String] = [:], body: Data)
    /// A 200 whose body arrives in these pieces (streaming).
    case chunks(headers: [String: String], [Data])
    case error(URLError.Code)

    static func json(_ status: Int = 200, _ object: Any, headers: [String: String] = [:]) -> StubReply {
        .http(status, headers: headers, body: try! JSONSerialization.data(withJSONObject: object))
    }

    /// `{"detail": {"status": ..., "message": ...}}` like the live API.
    static func detail(_ status: Int, _ code: String?, _ message: String, headers: [String: String] = [:]) -> StubReply {
        var d: [String: Any] = ["message": message, "type": "error"]
        if let code { d["status"] = code; d["code"] = code }
        return .json(status, ["detail": d], headers: headers)
    }

    static func wav(_ data: Data = sampleWAV()) -> StubReply {
        .http(200, headers: ["content-type": "audio/wav", "character-cost": "33"], body: data)
    }
}

/// A small valid 16-bit mono 24 kHz WAV.
func sampleWAV(frames: Int = 240) -> Data {
    var out = Data()
    func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
    func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { out.append(contentsOf: $0) } }
    let payload = frames * 2
    out.append(contentsOf: Array("RIFF".utf8)); u32(36 + payload)
    out.append(contentsOf: Array("WAVE".utf8))
    out.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(24_000); u32(48_000); u16(2); u16(16)
    out.append(contentsOf: Array("data".utf8)); u32(payload)
    out.append(Data(count: payload))
    return out
}

/// One test's stub, found by the key it sends, so tests run in parallel.
final class Stub: @unchecked Sendable {
    let key: String
    private let lock = NSLock()
    private var _requests: [RecordedRequest] = []
    private var _replies: [StubReply]
    private var _sleeps: [Duration] = []

    init(replies: [StubReply]) {
        key = "sk_test_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        _replies = replies
        StubRegistry.shared.register(self)
    }

    var requests: [RecordedRequest] { lock.withLock { _requests } }
    var sleeps: [Duration] { lock.withLock { _sleeps } }

    func recordSleep(_ d: Duration) { lock.withLock { _sleeps.append(d) } }

    func setReplies(_ replies: [StubReply]) { lock.withLock { _replies = replies } }

    /// Records the request and returns the next reply (the last one repeats).
    func handle(_ request: RecordedRequest) -> StubReply {
        lock.withLock {
            _requests.append(request)
            return _replies.count > 1 ? _replies.removeFirst() : _replies[0]
        }
    }

    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return config
    }

    /// A client whose stored key is this stub's key (or `key`; nil means no key stored).
    func makeClient(key: String?? = .none, retryDelays: [Duration] = ElevenLabsClient.defaultRetryDelays) -> ElevenLabsClient {
        let k: String? = key ?? self.key
        return ElevenLabsClient(
            configuration: Self.configuration, retryDelays: retryDelays,
            sleep: { [weak self] d in self?.recordSleep(d) }, apiKey: { k })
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
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let stub = StubRegistry.shared.stub(for: request.value(forHTTPHeaderField: "xi-api-key")) else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream { body = Self.readAll(stream) }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "", url: request.url!, headers: request.allHTTPHeaderFields ?? [:], body: body)
        switch stub.handle(recorded) {
        case .http(let status, let headers, let data):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .chunks(let headers, let pieces):
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for piece in pieces { client?.urlProtocol(self, didLoad: piece) }
            client?.urlProtocolDidFinishLoading(self)
        case .error(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}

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

func caughtError(_ body: () async throws -> Void) async -> ProviderError? {
    do { try await body(); return nil } catch { return error as? ProviderError }
}

func speechRequest(
    text: String = "สวัสดี <laugh> นะ", voice: String = "CwhRBWXzGAHq8TQ4Fs17", lang: String = "th",
    tone: ToneID? = .warm, register: Register? = .casual
) -> SpeechRequest {
    SpeechRequest(text: text, style: "ignored by ElevenLabs", voice: voice, lang: lang, tone: tone, register: register)
}
