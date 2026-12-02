import Foundation
import Synchronization
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Streamed text to speech for live conversations:
/// `POST /v1/text-to-speech/{voice_id}/stream?output_format=pcm_24000`, raw PCM (signed 16-bit
/// little-endian, mono, 24 kHz) passed on as it arrives, so playback can start before the speech
/// is complete. `request.voice` is the ElevenLabs voice id.
///
/// The text is sent plain: no leading delivery tag and no inline tags (the slow path's
/// `ElevenLabsDelivery.script`), since a turbo model may read bracketed tags aloud. Usage is
/// recorded when the stream ends, and the generation is removed from the account's history after
/// it, as `ElevenLabsSpeech` does.
public struct ElevenLabsStreamingSpeech: StreamingSpeechProvider {
    public static let defaultModel = "eleven_v4_turbo"
    public static let outputFormat = "pcm_24000"
    public static let sampleRate = 24_000
    /// No audio for this long fails the stream.
    public static let idleTimeout: TimeInterval = 20

    public let id = "elevenlabs"
    let client: ElevenLabsClient
    let model: ElevenLabsModelProvider
    let history: ElevenLabsSpeech.HistoryPolicy
    let onHistoryCleanup: (@Sendable (ElevenLabsSpeech.HistoryCleanup) -> Void)?

    public init(
        client: ElevenLabsClient, model: @escaping ElevenLabsModelProvider = { ElevenLabsStreamingSpeech.defaultModel },
        history: ElevenLabsSpeech.HistoryPolicy = .keep,
        onHistoryCleanup: (@Sendable (ElevenLabsSpeech.HistoryCleanup) -> Void)? = nil
    ) {
        self.client = client
        self.model = model
        self.history = history
        self.onHistoryCleanup = onHistoryCleanup
    }

    public func stream(_ request: SpeechRequest) async throws -> SpeechStream {
        guard ElevenLabsVoiceID.isValid(request.voice) else { throw ProviderError(ElevenLabsMessages.missingVoice) }
        let modelId = Self.modelId(await model())
        let body = try Self.body(for: request, model: modelId)
        let recorder = ProviderUsage.recorder
        let meter = CallMeter()
        let started = Date()
        let clock = ContinuousClock.now
        @Sendable func record(characters: Int?, bytes: Int, errorCode: String?) {
            recorder?.record(
                ProviderCallUsage(
                    provider: "elevenlabs", label: "speech", model: modelId,
                    audioSeconds: bytes > 0 ? Double(bytes) / Double(Self.sampleRate * 2) : nil, characters: characters,
                    milliseconds: ProviderUsage.milliseconds(since: clock), attempts: max(1, meter.attempts),
                    outcome: errorCode == nil ? .success : .failure, errorCode: errorCode, startedAt: started))
        }

        let key: String
        do {
            key = try await client.resolvedKey(nil)
        } catch {
            meter.fail("missing_key")
            record(characters: nil, bytes: 0, errorCode: "missing_key")
            throw error
        }
        var query = [URLQueryItem(name: "output_format", value: Self.outputFormat)]
        if history == .zeroRetention { query.append(URLQueryItem(name: "enable_logging", value: "false")) }
        var urlRequest = client.makeRequest(
            "POST", path: "v1/text-to-speech/\(request.voice)/stream", query: query, json: body, accept: "*/*",
            timeout: .seconds(Self.idleTimeout), key: key)
        urlRequest.timeoutInterval = Self.idleTimeout
        let context = ErrorContext(model: modelId, voiceCall: true)

        // One quick retry, only before any audio (busy, server error, network).
        var response: HTTPURLResponse!
        var audio: AsyncThrowingStream<Data, any Error>!
        for attempt in 0..<2 {
            meter.attempt()
            do {
                let (head, chunks) = try await HTTPStream.start(urlRequest, configuration: client.configuration)
                guard (200..<300).contains(head.statusCode) else {
                    let errorBody = await HTTPStream.collect(chunks)
                    throw AttemptFailure.http(status: head.statusCode, body: errorBody, response: head, key: key, context: context)
                }
                (response, audio) = (head, chunks)
                break
            } catch let failure as AttemptFailure {
                meter.fail(failure.logCode.lowercased().replacingOccurrences(of: " ", with: "_"))
                guard failure.error.retryable, attempt == 0 else {
                    record(characters: nil, bytes: 0, errorCode: meter.errorCode ?? "error")
                    throw failure.error
                }
                try await Task.sleep(for: min(failure.retryAfter ?? .seconds(1), .seconds(1)))
            } catch {
                if isCancelled(error) {
                    record(characters: nil, bytes: 0, errorCode: "cancelled")
                    throw CancellationError()
                }
                let failure = AttemptFailure.transport(error, label: "speech")
                meter.fail(failure.logCode.lowercased().replacingOccurrences(of: " ", with: "_"))
                guard attempt == 0 else {
                    record(characters: nil, bytes: 0, errorCode: meter.errorCode ?? "error")
                    throw failure.error
                }
                try await Task.sleep(for: .seconds(1))
            }
        }

        let head: HTTPURLResponse = response
        let source: AsyncThrowingStream<Data, any Error> = audio
        let characters = ElevenLabsSpeech.billedCharacters(head, body: body)
        let client = self.client
        let history = self.history
        let onHistoryCleanup = self.onHistoryCleanup
        let (out, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        let pump = Task {
            var aligner = PCMChunkAligner()
            var bytes = 0
            var failure: (any Error)?
            do {
                for try await chunk in source {
                    try Task.checkCancellation()
                    let even = aligner.push(chunk)
                    bytes += even.count
                    if !even.isEmpty { continuation.yield(even) }
                }
            } catch {
                failure = error
            }
            if failure == nil, bytes == 0 { failure = ProviderError(ElevenLabsMessages.unexpectedAudio) }
            let code: String? =
                failure.map { e in
                    if isCancelled(e) { return "cancelled" }
                    if let u = e as? URLError { return u.code == .timedOut ? "timeout" : "urlerror_\(u.code.rawValue)" }
                    return "unexpected_audio"
                }
            record(characters: characters, bytes: bytes, errorCode: code)
            if history == .deleteAfterSynthesis {
                await ElevenLabsSpeech.deleteHistoryItem(head, client: client, onCleanup: onHistoryCleanup)
            }
            if let failure {
                continuation.finish(throwing: isCancelled(failure) ? CancellationError() : Self.mapStreamError(failure))
            } else {
                continuation.finish()
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return SpeechStream(sampleRate: Self.sampleRate, chunks: out)
    }

    static func mapStreamError(_ error: any Error) -> any Error {
        if error is ProviderError { return error }
        if let u = error as? URLError {
            return AttemptFailure.transport(u, label: "speech").error
        }
        return ProviderError("ElevenLabs speech broke off.", retryable: true)
    }

    /// A blank override means the default.
    static func modelId(_ value: String) -> String {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? defaultModel : t
    }

    struct Body: Encodable {
        var text: String
        var model_id: String
        var language_code: String?
        var voice_settings: ElevenLabsSpeech.Body.VoiceSettings
    }

    static func body(for request: SpeechRequest, model: String) throws -> Data {
        let body = Body(
            text: ElevenLabsDelivery.plainText(request.text), model_id: model,
            language_code: ElevenLabsSpeech.languageCode(request.lang),
            voice_settings: .init(
                stability: ElevenLabsDelivery.stability(tone: request.tone, register: request.register, model: model),
                similarity_boost: ElevenLabsDelivery.similarityBoost))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(body)
    }
}

private func isCancelled(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    if let u = error as? URLError, u.code == .cancelled { return true }
    return false
}

extension ElevenLabsDelivery {
    /// `text` with every tag removed (app tags and anything in brackets): for models that would
    /// read tags aloud.
    public static func plainText(_ text: String) -> String {
        var s = convertTags(text)
        s = s.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " ([,.!?;:…])", with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
