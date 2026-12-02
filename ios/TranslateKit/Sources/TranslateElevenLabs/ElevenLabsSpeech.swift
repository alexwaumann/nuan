import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Supplies the model id per request, so a change in Settings > Advanced > Models applies at once.
public typealias ElevenLabsModelProvider = @Sendable () async -> String

/// Text to speech with ElevenLabs: `POST /v1/text-to-speech/{voice_id}?output_format=wav_24000`.
/// `request.voice` is the ElevenLabs voice id; `request.style` is ignored (delivery comes from
/// `request.tone` and `request.register`, see `ElevenLabsDelivery`). Returns the WAV file as sent
/// (RIFF, 16-bit mono 24 kHz).
public struct ElevenLabsSpeech: SpeechProvider {
    public static let defaultModel = "eleven_v4"
    public static let outputFormat = "wav_24000"
    public static let timeout: Duration = .seconds(120)
    public static let historyTimeout: Duration = .seconds(20)

    /// What happens to the generation in the account's speech history.
    public enum HistoryPolicy: Sendable, Equatable {
        /// Kept in the history (the ElevenLabs default; the app, which uses the owner's own key).
        case keep
        /// Sent with `enable_logging=false` (Zero Retention Mode). ElevenLabs documents it as
        /// available to Enterprise customers only.
        case zeroRetention
        /// After each generation, the history item named in the response's `history-item-id`
        /// header is deleted with `DELETE /v1/history/{id}`. Never fails the speech call.
        case deleteAfterSynthesis
    }

    /// The outcome of `deleteAfterSynthesis` for one call (content-free).
    public enum HistoryCleanup: Sendable, Equatable {
        case deleted
        /// The response carried no `history-item-id` header, so there was nothing to delete.
        case noHistoryItemId
        /// The delete call failed; `code` is a short code such as "http_403".
        case failed(code: String)
    }

    public let id = "elevenlabs"
    let client: ElevenLabsClient
    let model: ElevenLabsModelProvider
    let history: HistoryPolicy
    let onHistoryCleanup: (@Sendable (HistoryCleanup) -> Void)?

    public init(
        client: ElevenLabsClient, model: @escaping ElevenLabsModelProvider = { ElevenLabsSpeech.defaultModel },
        history: HistoryPolicy = .keep, onHistoryCleanup: (@Sendable (HistoryCleanup) -> Void)? = nil
    ) {
        self.client = client
        self.model = model
        self.history = history
        self.onHistoryCleanup = onHistoryCleanup
    }

    public func synthesize(_ request: SpeechRequest) async throws -> Data {
        guard ElevenLabsVoiceID.isValid(request.voice) else { throw ProviderError(ElevenLabsMessages.missingVoice) }
        let modelId = await Self.modelId(model())
        var query = [URLQueryItem(name: "output_format", value: Self.outputFormat)]
        if history == .zeroRetention { query.append(URLQueryItem(name: "enable_logging", value: "false")) }
        let body = try Self.body(for: request, model: modelId)
        let meter = ProviderUsage.isRecording ? CallMeter() : nil
        let started = Date()
        let clock = ContinuousClock.now
        func record(characters: Int?, wav: Data?, errorCode: String?) {
            guard meter != nil else { return }
            ProviderUsage.record(
                ProviderCallUsage(
                    provider: id, label: "speech", model: modelId, audioSeconds: wav.flatMap(Self.wavSeconds),
                    characters: characters, milliseconds: ProviderUsage.milliseconds(since: clock),
                    attempts: max(1, meter?.attempts ?? 1), outcome: errorCode == nil ? .success : .failure,
                    errorCode: errorCode, startedAt: started))
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await client.request(
                "POST", path: "v1/text-to-speech/\(request.voice)", query: query, json: body, accept: "audio/wav",
                timeout: Self.timeout, label: "speech", context: ErrorContext(model: modelId, voiceCall: true), meter: meter)
        } catch {
            record(characters: nil, wav: nil, errorCode: meter?.errorCode ?? "error")
            throw error
        }
        let characters = Self.billedCharacters(response, body: body)
        if history == .deleteAfterSynthesis { await deleteHistoryItem(response) }
        guard data.count > 44, data.starts(with: Data("RIFF".utf8)) else {
            record(characters: characters, wav: nil, errorCode: "unexpected_audio")
            throw ProviderError(ElevenLabsMessages.unexpectedAudio)
        }
        record(characters: characters, wav: data, errorCode: nil)
        return data
    }

    /// Deletes the generation from the account's history; reports the outcome, never throws.
    private func deleteHistoryItem(_ response: HTTPURLResponse) async {
        await Self.deleteHistoryItem(response, client: client, onCleanup: onHistoryCleanup)
    }

    /// Deletes the history item named in `response`'s `history-item-id` header (shared with
    /// `ElevenLabsStreamingSpeech`). Reports the outcome, never throws.
    static func deleteHistoryItem(
        _ response: HTTPURLResponse, client: ElevenLabsClient, onCleanup: (@Sendable (HistoryCleanup) -> Void)?
    ) async {
        guard let itemId = response.value(forHTTPHeaderField: "history-item-id")?.trimmingCharacters(in: .whitespaces),
            !itemId.isEmpty, itemId.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else {
            ElevenLabsClient.log.warning("history item id missing", code: "no_header")
            onCleanup?(.noHistoryItemId)
            return
        }
        let first = await deleteOnce(itemId, client: client)
        guard first == "http_404" else {
            report(first, onCleanup: onCleanup)
            return
        }
        // ElevenLabs can answer "not found" for a moment after a generation, before the item is
        // saved. Try again a few times, off the caller's path so the audio is not held back.
        Task {
            var code: String? = first
            for delay in historyRetryDelays {
                try? await client.sleep(delay)
                code = await deleteOnce(itemId, client: client)
                if code != "http_404" { break }
            }
            report(code, onCleanup: onCleanup)
        }
    }

    /// How long to wait before each further try when the item is not found yet.
    static let historyRetryDelays: [Duration] = [.seconds(1), .seconds(3), .seconds(8)]

    /// One delete call; nil when the item was deleted, else a short code such as "http_404".
    private static func deleteOnce(_ itemId: String, client: ElevenLabsClient) async -> String? {
        let meter = CallMeter()
        do {
            _ = try await client.request(
                "DELETE", path: "v1/history/\(itemId)", timeout: Self.historyTimeout, label: "history-delete", meter: meter)
            return nil
        } catch {
            return meter.errorCode ?? "error"
        }
    }

    private static func report(_ code: String?, onCleanup: (@Sendable (HistoryCleanup) -> Void)?) {
        guard let code else {
            onCleanup?(.deleted)
            return
        }
        ElevenLabsClient.log.warning("history delete failed", code: code)
        onCleanup?(.failed(code: code))
    }

    /// Characters ElevenLabs billed: the `character-cost` header when sent, else the Unicode
    /// scalars of the text sent.
    static func billedCharacters(_ response: HTTPURLResponse, body: Data) -> Int? {
        if let header = response.value(forHTTPHeaderField: "character-cost"), let n = Int(header.trimmingCharacters(in: .whitespaces)) {
            return n
        }
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let text = object["text"] as? String
        else { return nil }
        return text.unicodeScalars.count
    }

    /// Seconds of audio in a 16-bit mono 24 kHz WAV (header size excluded).
    static func wavSeconds(_ wav: Data) -> Double? {
        guard wav.count > 44 else { return nil }
        return Double(wav.count - 44) / Double(24_000 * 2)
    }

    /// A blank override means the default.
    static func modelId(_ value: String) -> String {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? defaultModel : t
    }

    /// The base language code ("th-TH" -> "th").
    static func languageCode(_ lang: String) -> String? {
        let base = lang.split(separator: "-").first.map { $0.lowercased() } ?? ""
        return base.isEmpty ? nil : base
    }

    struct Body: Encodable {
        struct VoiceSettings: Encodable {
            var stability: Double
            var similarity_boost: Double
        }
        var text: String
        var model_id: String
        var language_code: String?
        var voice_settings: VoiceSettings
    }

    static func body(for request: SpeechRequest, model: String) throws -> Data {
        let body = Body(
            text: ElevenLabsDelivery.script(request.text, tone: request.tone, register: request.register),
            model_id: model, language_code: languageCode(request.lang),
            voice_settings: Body.VoiceSettings(
                stability: ElevenLabsDelivery.stability(tone: request.tone, register: request.register, model: model),
                similarity_boost: ElevenLabsDelivery.similarityBoost))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(body)
    }
}
