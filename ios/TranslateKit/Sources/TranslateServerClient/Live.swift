import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Live conversations (server/API.md, "Live"): a turn is one request and response; speech streams
// back as raw PCM while it is generated.

/// `POST /v1/live/turns`.
public struct LiveTurnRequest: Codable, Sendable, Equatable {
    /// Who is talking in `audio`.
    public var speaker: LiveSpeaker
    public var owner: OwnerProfile
    /// The person across the table.
    public var other: LivePerson
    /// The formality the owner picked; applies to the owner's words.
    public var register: Register
    public var audio: AudioUpload
    /// Earlier turns, oldest first, at most `LiveLimits.maxContextTurns`.
    public var context: [LiveContextTurn]?

    public init(
        speaker: LiveSpeaker, owner: OwnerProfile, other: LivePerson, register: Register, audio: AudioUpload,
        context: [LiveContextTurn]? = nil
    ) {
        self.speaker = speaker
        self.owner = owner
        self.other = other
        self.register = register
        self.audio = audio
        self.context = context
    }
}

public struct LiveTurnResponse: Codable, Sendable, Equatable {
    /// False when nothing intelligible was said (both texts are then empty).
    public var heard: Bool
    public var transcript: String
    public var translation: String
    public var sourceLang: String
    public var targetLang: String

    public init(heard: Bool, transcript: String, translation: String, sourceLang: String, targetLang: String) {
        self.heard = heard
        self.transcript = transcript
        self.translation = translation
        self.sourceLang = sourceLang
        self.targetLang = targetLang
    }
}

/// `POST /v1/live/speech`.
public struct LiveSpeechRequest: Codable, Sendable, Equatable {
    public var text: String
    public var lang: String
    /// An ElevenLabs voice from `GET /v1/voices`.
    public var voice: VoiceChoice
    public var register: Register?

    public init(text: String, lang: String, voice: VoiceChoice, register: Register? = nil) {
        self.text = text
        self.lang = lang
        self.voice = voice
        self.register = register
    }
}

/// What a live conversation needs from Nuan's server. `ServerClient` is the real one; the
/// pipeline has a fake for tests, previews and `-UseFakeProviders`.
public protocol LiveInterpreting: Sendable {
    /// Transcribes and interprets one turn.
    func liveTurn(_ request: LiveTurnRequest) async throws -> LiveTurnResponse
    /// Speaks a translation. Returns once the server accepted it (refusals throw `ServerError`);
    /// the audio then arrives in whole 16-bit samples. A broken connection ends the stream with a
    /// `ServerError` (unreachable).
    func liveSpeech(_ request: LiveSpeechRequest) async throws -> SpeechStream
}

extension ServerClient: LiveInterpreting {
    public func liveTurn(_ request: LiveTurnRequest) async throws -> LiveTurnResponse {
        let body = try WireJSON.encoder().encode(request)
        return try decodeLive(LiveTurnResponse.self, try await authorized("POST", "v1/live/turns", body: body, held: Self.liveTurnLimit).0)
    }

    public func liveSpeech(_ request: LiveSpeechRequest) async throws -> SpeechStream {
        let body = try WireJSON.encoder().encode(request)
        guard let url = url("v1/live/speech", query: []) else { throw ServerError.badResponse("bad URL") }
        var lastError: ServerError?
        for _ in 0..<2 {
            let token = try await sessionToken()
            var r = URLRequest(url: url, timeoutInterval: Self.liveSpeechLimit)
            r.httpMethod = "POST"
            r.setValue("audio/pcm", forHTTPHeaderField: "Accept")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.httpBody = body
            let request = r
            let configuration = self.configuration
            let head: HTTPURLResponse
            let chunks: AsyncThrowingStream<Data, any Error>
            do {
                // The answer starts once the voice service accepted the text; an unreachable
                // server is noticed by the reachability check, not by waiting out the limit.
                (head, chunks) = try await whileReachable { try await HTTPStream.start(request, configuration: configuration) }
            } catch let e as ServerError {
                throw e
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                Self.log.warning("live speech failed", code: (error as? URLError).map { "urlerror_\($0.code.rawValue)" } ?? "error")
                throw ServerError.unreachable()
            }
            if (200..<300).contains(head.statusCode) {
                let rate = head.value(forHTTPHeaderField: "X-Sample-Rate").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                return SpeechStream(sampleRate: rate ?? 24_000, chunks: Self.aligned(chunks))
            }
            let e = Self.error(from: await HTTPStream.collect(chunks), head)
            guard e.status == 401, e.code == "unauthorized" else { throw e }
            await invalidateSession(token)
            lastError = e
        }
        throw lastError ?? ServerError(code: "unauthorized", status: 401)
    }

    /// Whole 16-bit samples; transport failures become `ServerError.unreachable`.
    static func aligned(_ source: AsyncThrowingStream<Data, any Error>) -> AsyncThrowingStream<Data, any Error> {
        let (out, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        let pump = Task {
            var aligner = PCMChunkAligner()
            do {
                for try await chunk in source {
                    let even = aligner.push(chunk)
                    if !even.isEmpty { continuation.yield(even) }
                }
                continuation.finish()
            } catch {
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                continuation.finish(throwing: cancelled ? CancellationError() : ServerError.unreachable("speech broke off"))
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return out
    }

    private func decodeLive<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try WireJSON.decoder().decode(type, from: data)
        } catch {
            Self.log.warning("undecodable answer", code: String(describing: T.self))
            throw ServerError.badResponse("undecodable \(T.self)")
        }
    }
}
