import Fluent
import Foundation
import TranslateCore
import TranslateStages
import Vapor

// Live conversations (API.md, "Live"): two direct requests, no background job and nothing stored
// but usage. A turn's audio, transcript and translation, and the text spoken, exist in memory only
// while the request runs.

/// `POST /v1/live/turns`.
public struct LiveTurnRequest: Content, Sendable, Equatable {
    /// Who is talking in `audio`.
    public var speaker: LiveSpeaker
    public var owner: OwnerProfile
    /// The person across the table.
    public var other: LivePerson
    /// The formality the owner picked (applies to the owner's words).
    public var register: Register
    public var audio: AudioUpload
    /// Earlier turns, oldest first.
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

public struct LiveTurnResponse: Content, Sendable, Equatable {
    /// False when there was no intelligible speech (then both texts are empty).
    public var heard: Bool
    /// What was said, in `sourceLang`.
    public var transcript: String
    /// What it means, in `targetLang`.
    public var translation: String
    public var sourceLang: String
    public var targetLang: String
}

/// `POST /v1/live/speech`.
public struct LiveSpeechRequest: Content, Sendable, Equatable {
    /// The text to speak (a turn's translation).
    public var text: String
    /// Its language.
    public var lang: String
    /// An ElevenLabs voice this device may use.
    public var voice: VoiceChoice
    public var register: Register?

    public init(text: String, lang: String, voice: VoiceChoice, register: Register? = nil) {
        self.text = text
        self.lang = lang
        self.voice = voice
        self.register = register
    }
}

/// Live requests running now: per-device and server-wide concurrency, and the allowance estimate
/// each one holds until it ends.
public actor LiveSlots {
    private var byDevice: [UUID: Int] = [:]
    private var heldByDevice: [UUID: Double] = [:]
    private var total = 0

    public init() {}

    public func reserve(device: UUID, perDevice: Int, total limit: Int, estimateUSD: Double) -> JobRunner.Reservation {
        if total >= limit { return .serverBusy }
        if byDevice[device, default: 0] >= perDevice { return .deviceBusy }
        byDevice[device, default: 0] += 1
        heldByDevice[device, default: 0] += estimateUSD
        total += 1
        return .ok
    }

    public func release(device: UUID, estimateUSD: Double) {
        let n = byDevice[device, default: 0] - 1
        byDevice[device] = n > 0 ? n : nil
        let held = heldByDevice[device, default: 0] - estimateUSD
        heldByDevice[device] = n > 0 ? max(0, held) : nil
        total = max(0, total - 1)
    }

    public func held(device: UUID) -> Double { heldByDevice[device, default: 0] }
    public var running: Int { total }
}

enum LiveService {
    /// The usage rows' `job_kind`; the call labels are "live-turn" and "speech".
    static let usageKind = "live"
    static let turnLabel = "live-turn"

    // MARK: Turn

    static func turn(_ req: Request) async throws -> LiveTurnResponse {
        let ctx = req.nuan
        let device = try req.device
        let deviceID = try req.deviceID
        let live = ctx.config.live
        let body = try req.content.decode(LiveTurnRequest.self)

        // Validation (never echoes values).
        let owner = try JobService.language(body.owner.lang, "owner.lang")
        let otherLanguage = try JobService.language(body.other.lang, "other.lang")
        guard owner.code != otherLanguage.code else {
            throw APIError.invalid("owner.lang and other.lang must be different languages.")
        }
        let limits = ctx.config.limits
        for (value, field) in [
            (body.other.name, "other.name"), (body.other.relationship, "other.relationship"),
            (body.other.origin, "other.origin"), (body.other.notes, "other.notes"),
        ] {
            try JobService.check(value, max: limits.maxProfileFieldCharacters, field)
        }
        let context = body.context ?? []
        if context.count > live.maxContextTurns {
            throw APIError.invalid("context has more than \(live.maxContextTurns) turns.")
        }
        for (i, t) in context.enumerated() {
            try JobService.check(t.transcript, max: LiveLimits.maxContextCharacters, "context.\(i).transcript")
            try JobService.check(t.translation, max: LiveLimits.maxContextCharacters, "context.\(i).translation")
        }
        let audio = try checkAudio(body.audio, live: live)

        // Limits and allowance.
        let now = ctx.clock()
        if let wait = await ctx.limiter.hit("live-turns:\(deviceID)", limit: live.turnsPerMinute, per: 60, now: now) {
            ctx.log.log(.notice, .rateLimited, [.device: .id(deviceID), .code: .code("live_turns_per_minute")])
            throw APIError.rateLimited(retryAfter: wait)
        }
        let today = try await UsageCallRecord.query(on: req.db)
            .filter(\.$deviceID == deviceID).filter(\.$jobKind == usageKind).filter(\.$stage == turnLabel)
            .filter(\.$createdAt >= now.addingTimeInterval(-86_400)).count()
        if today >= live.turnsPerDay {
            ctx.log.log(.notice, .rateLimited, [.device: .id(deviceID), .code: .code("live_turns_per_day")])
            throw APIError.rateLimited(retryAfter: 3600)
        }
        let estimate = live.turnEstimateUSD
        try await checkAllowance(device, estimate: estimate, ctx: ctx, on: req.db)
        try await reserve(deviceID, estimate: estimate, ctx: ctx)

        let start = ContinuousClock.now
        let sink = UsageSink(db: req.db, prices: ctx.prices, owner: .init(deviceID: deviceID, jobID: nil, kind: usageKind), log: ctx.log)
        let recorder = UsageRecorder(onRecord: { sink.add($0) })
        let input = Stages.LiveTurnInput(
            speaker: body.speaker, ownerGender: body.owner.gender, owner: owner, other: body.other,
            otherLanguage: otherLanguage, register: body.register, context: context, audio: audio)
        let stages = Stages(reasoning: ctx.providers.live, options: ctx.config.stageOptions)
        let result: Result<LiveTurnOutput, any Error>
        do {
            result = .success(
                try await ProviderUsage.$recorder.withValue(recorder) { try await stages.liveTurn(input, effort: live.effort) })
        } catch {
            result = .failure(error)
        }
        await sink.flush()
        await ctx.liveSlots.release(device: deviceID, estimateUSD: estimate)
        let cost = recorder.calls.compactMap { ctx.prices.cost(of: $0) }.reduce(0, +)
        var fields: [SafeLog.Field: SafeLog.Value] = [
            .device: .id(deviceID), .speaker: .code(body.speaker.rawValue), .bytes: .int(body.audio.data.count),
            .count: .int(recorder.calls.count), .cost: .double(cost), .ms: .int(milliseconds(since: start)),
        ]
        switch result {
        case .success(let output):
            fields[.code] = .code(output.isEmpty ? "no_speech" : "ok")
            ctx.log.log(.info, .liveTurn, fields)
            return LiveTurnResponse(
                heard: !output.isEmpty, transcript: output.transcript, translation: output.translation,
                sourceLang: input.source.code, targetLang: input.target.code)
        case .failure(let error):
            if isCancellationError(error) { throw CancellationError() }
            let api = apiError(forProvider: error)
            fields[.code] = .code(api.code)
            ctx.log.log(.warning, .liveTurn, fields)
            throw api
        }
    }

    static func checkAudio(_ upload: AudioUpload, live: ServerConfig.Live) throws -> AudioInput {
        guard let format = AudioProbe.format(mimeType: upload.mimeType) else {
            throw APIError(
                .unsupportedMediaType, "unsupported_audio", "Send audio as audio/mp4 (m4a), audio/ogg (Opus) or audio/wav.")
        }
        guard upload.data.count <= live.maxAudioBytes else {
            throw APIError(.payloadTooLarge, "audio_too_large", "The recording is too large for a live turn.")
        }
        guard let seconds = AudioProbe.duration(upload.data, format: format) else {
            throw APIError(.badRequest, "audio_unreadable", "The audio could not be read as \(format.rawValue).")
        }
        // A little slack for container rounding.
        guard seconds <= live.maxTurnSeconds + 1 else {
            throw APIError(.payloadTooLarge, "audio_too_long", "A live turn can be at most \(Int(live.maxTurnSeconds)) seconds.")
        }
        return AudioInput(data: upload.data, mimeType: format.mimeType)
    }

    // MARK: Speech

    static func speech(_ req: Request) async throws -> Response {
        let ctx = req.nuan
        let device = try req.device
        let deviceID = try req.deviceID
        let live = ctx.config.live
        let body = try req.content.decode(LiveSpeechRequest.self)

        let language = try JobService.language(body.lang, "lang")
        let text = JSString.trim(body.text)
        guard !text.isEmpty else { throw APIError.invalid("text is empty.") }
        guard text.utf16.count <= live.maxSpeechCharacters else {
            throw APIError.invalid("text is longer than \(live.maxSpeechCharacters) characters.")
        }
        guard body.voice.provider == .elevenlabs else {
            throw APIError.invalid("Live conversations speak with ElevenLabs voices only.")
        }
        guard try await VoiceService.allowedVoice(body.voice.provider, body.voice.voiceId, device: device, ctx: ctx, on: req.db) != nil
        else {
            throw APIError(.forbidden, "voice_not_allowed", "This voice is not available to this device.")
        }
        guard let provider = ctx.providers.liveSpeech else {
            throw APIError(.serviceUnavailable, "speech_unavailable", "Speech with ElevenLabs is not available.")
        }

        let now = ctx.clock()
        if let wait = await ctx.limiter.hit("live-speech:\(deviceID)", limit: live.speechPerMinute, per: 60, now: now) {
            ctx.log.log(.notice, .rateLimited, [.device: .id(deviceID), .code: .code("live_speech_per_minute")])
            throw APIError.rateLimited(retryAfter: wait)
        }
        let spoken = Languages.prepareSpeechText(text, for: language)
        let perThousand =
            ctx.prices.price(provider: "elevenlabs", model: live.speechModel, at: now)?.perThousandCharacters ?? 0
        let estimate = Double(spoken.unicodeScalars.count) * perThousand / 1000
        try await checkAllowance(device, estimate: estimate, ctx: ctx, on: req.db)
        try await reserve(deviceID, estimate: estimate, ctx: ctx)

        let start = ContinuousClock.now
        let db = req.db
        let sink = UsageSink(db: db, prices: ctx.prices, owner: .init(deviceID: deviceID, jobID: nil, kind: usageKind), log: ctx.log)
        let recorder = UsageRecorder(onRecord: { sink.add($0) })
        let request = SpeechRequest(text: spoken, style: "", voice: body.voice.voiceId, lang: language.code, tone: nil, register: body.register)
        let stream: SpeechStream
        do {
            stream = try await ProviderUsage.$recorder.withValue(recorder) { try await provider.stream(request) }
        } catch {
            await sink.flush()
            await ctx.liveSlots.release(device: deviceID, estimateUSD: estimate)
            if isCancellationError(error) { throw CancellationError() }
            let api = apiError(forSpeech: error)
            ctx.log.log(.warning, .liveSpeech, [
                .device: .id(deviceID), .code: .code(api.code), .ms: .int(milliseconds(since: start)),
            ])
            throw api
        }

        var headers = HTTPHeaders()
        headers.contentType = HTTPMediaType(type: "audio", subType: "pcm", parameters: ["rate": String(stream.sampleRate), "channels": "1"])
        headers.replaceOrAdd(name: "X-Sample-Rate", value: String(stream.sampleRate))
        headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        let log = ctx.log
        let slots = ctx.liveSlots
        let prices = ctx.prices
        let audioBody = Response.Body(asyncStream: { writer in
            var bytes = 0
            var outcome = "ok"
            do {
                for try await chunk in stream.chunks {
                    bytes += chunk.count
                    try await writer.write(.buffer(ByteBuffer(data: chunk)))
                }
                try await writer.write(.end)
            } catch {
                outcome = isCancellationError(error) ? "cancelled" : "broke_off"
                try? await writer.write(.error(error))
            }
            await sink.flush()
            await slots.release(device: deviceID, estimateUSD: estimate)
            let cost = recorder.calls.compactMap { prices.cost(of: $0) }.reduce(0, +)
            log.log(outcome == "ok" ? .info : .warning, .liveSpeech, [
                .device: .id(deviceID), .code: .code(outcome), .bytes: .int(bytes), .cost: .double(cost),
                .ms: .int(milliseconds(since: start)),
            ])
        })
        return Response(status: .ok, headers: headers, body: audioBody)
    }

    // MARK: Shared

    static func checkAllowance(_ device: DeviceRecord, estimate: Double, ctx: NuanContext, on db: any Database) async throws {
        guard let allowance = try await Allowance.status(device, config: ctx.config, on: db, now: ctx.clock()) else { return }
        let liveHeld = await ctx.liveSlots.held(device: try device.requireID())
        if allowance.spentUSD + allowance.heldUSD + liveHeld + estimate > allowance.limitUSD {
            throw APIError(.paymentRequired, "allowance_exhausted", "This device has used its allowance for now.")
        }
    }

    static func reserve(_ deviceID: UUID, estimate: Double, ctx: NuanContext) async throws {
        let live = ctx.config.live
        switch await ctx.liveSlots.reserve(
            device: deviceID, perDevice: live.maxConcurrentPerDevice, total: live.maxRunning, estimateUSD: estimate)
        {
        case .ok: return
        case .deviceBusy:
            throw APIError(.tooManyRequests, "too_many_requests", "Too many live requests from this device at once.")
        case .serverBusy:
            throw APIError(.serviceUnavailable, "server_busy", "The server is busy. Try again shortly.")
        }
    }

    /// A model failure as an answer. Fixed wording: provider messages never reach the phone here.
    static func apiError(forProvider error: any Error) -> APIError {
        let (code, _) = JobService.classify(error)
        switch code {
        case "server_misconfigured":
            return APIError(.serviceUnavailable, code, "The server can't reach the translation service right now.")
        case "provider_unavailable":
            return APIError(.serviceUnavailable, code, "The translation service is busy. Try again.")
        case "input_too_large":
            return APIError(.payloadTooLarge, code, "The recording is too large.")
        case "invalid_output", "provider_error":
            return APIError(.badGateway, code, "The translation service could not interpret this turn. Try again.")
        default:
            return APIError(.internalServerError, "internal_error", "Something went wrong on the server.")
        }
    }

    static func apiError(forSpeech error: any Error) -> APIError {
        if let p = error as? ProviderError, p.retryable {
            return APIError(.serviceUnavailable, "provider_unavailable", "The voice service is busy. Try again.")
        }
        if error is ProviderError {
            return APIError(.badGateway, "provider_error", "The voice service could not speak this.")
        }
        return APIError(.internalServerError, "internal_error", "Something went wrong on the server.")
    }
}
