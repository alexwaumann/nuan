import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Speech delivered while it is generated: raw PCM, signed 16-bit little-endian, mono.
public struct SpeechStream: Sendable {
    public var sampleRate: Int
    /// The audio in pieces, in order. Ends when the speech is complete; throws when it broke off.
    public var chunks: AsyncThrowingStream<Data, any Error>

    public init(sampleRate: Int, chunks: AsyncThrowingStream<Data, any Error>) {
        self.sampleRate = sampleRate
        self.chunks = chunks
    }
}

/// Keeps 16-bit samples whole across network chunks of odd length: each `push` returns an even
/// number of bytes and carries the odd one over to the next.
public struct PCMChunkAligner: Sendable {
    private var carry: UInt8?

    public init() {}

    public mutating func push(_ data: Data) -> Data {
        var bytes = Data()
        bytes.reserveCapacity(data.count + 1)
        if let carry { bytes.append(carry) }
        bytes.append(data)
        if bytes.count % 2 == 1 {
            carry = bytes.removeLast()
        } else {
            carry = nil
        }
        return bytes
    }
}

/// A speech provider that streams (live conversations). Separate from `SpeechProvider`, which
/// returns a whole WAV file.
public protocol StreamingSpeechProvider: Sendable {
    var id: String { get }
    /// Starts speaking `request`. Returns once the provider accepted it, so a refusal (bad voice,
    /// no credits) throws here, before any audio; problems after that end `chunks` with an error.
    func stream(_ request: SpeechRequest) async throws -> SpeechStream
}

/// One HTTP exchange whose body is read as it arrives. Works with `URLProtocol` stubs and on
/// Linux (a data delegate rather than `URLSession.bytes`, which FoundationNetworking lacks).
public enum HTTPStream {
    /// Sends `request` on its own session and returns the response head and the body. Throws a
    /// `URLError` (or `CancellationError`) when no response arrives. Ending the iteration of `body`
    /// early, or cancelling the task that iterates it, cancels the request.
    public static func start(
        _ request: URLRequest, configuration: URLSessionConfiguration
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        let (body, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        let delegate = StreamDelegate(continuation: continuation)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        continuation.onTermination = { _ in
            task.cancel()
            session.finishTasksAndInvalidate()
        }
        let response: HTTPURLResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                delegate.setResponseContinuation(c)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (response, body)
    }

    /// Reads a whole (error) body, at most `limit` bytes.
    public static func collect(_ body: AsyncThrowingStream<Data, any Error>, limit: Int = 64 * 1024) async -> Data {
        var out = Data()
        do {
            for try await chunk in body {
                out.append(chunk.prefix(max(0, limit - out.count)))
                if out.count >= limit { break }
            }
        } catch {}
        return out
    }
}

private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct State {
        var response: CheckedContinuation<HTTPURLResponse, any Error>?
        var delivered = false
        var pendingError: (any Error)?
    }

    private let state = Mutex(State())
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation

    init(continuation: AsyncThrowingStream<Data, any Error>.Continuation) {
        self.continuation = continuation
    }

    func setResponseContinuation(_ c: CheckedContinuation<HTTPURLResponse, any Error>) {
        let early = state.withLock { s -> (any Error)? in
            if let e = s.pendingError { return e }
            s.response = c
            return nil
        }
        if let early { c.resume(throwing: early) }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let c = state.withLock { s -> CheckedContinuation<HTTPURLResponse, any Error>? in
            s.delivered = true
            defer { s.response = nil }
            return s.response
        }
        if let http = response as? HTTPURLResponse {
            c?.resume(returning: http)
            completionHandler(.allow)
        } else {
            c?.resume(throwing: URLError(.badServerResponse))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (c, delivered) = state.withLock { s -> (CheckedContinuation<HTTPURLResponse, any Error>?, Bool) in
            defer { s.response = nil }
            if !s.delivered, s.response == nil { s.pendingError = error ?? URLError(.badServerResponse) }
            return (s.response, s.delivered)
        }
        if !delivered { c?.resume(throwing: error ?? URLError(.badServerResponse)) }
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
        session.finishTasksAndInvalidate()
    }
}
