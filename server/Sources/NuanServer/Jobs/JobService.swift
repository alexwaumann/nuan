import Fluent
import Foundation
import TranslateCore
import TranslateGemini
import TranslateStages
import Vapor

/// A job's status as the phone sees it.
public struct JobView: Content, Sendable, Equatable {
    /// The id the phone chose.
    public var id: String
    public var kind: JobKind
    public var status: JobStatus
    public var createdAt: Date
    public var finishedAt: Date?
    /// When the result is deleted unless acknowledged first.
    public var expiresAt: Date?
    /// Content-free failure code ("failed", "lost").
    public var errorCode: String?
    /// For "succeeded" and "failed": the sealed result (see API.md).
    public var result: SealedResult?

    public struct SealedResult: Content, Sendable, Equatable {
        /// HPKE encapsulated key (65 bytes), base64.
        public var encapsulatedKey: Data
        /// AES-256-GCM ciphertext with the 16-byte tag appended, base64.
        public var ciphertext: Data
    }

    init(_ job: JobRecord) {
        id = job.clientID
        kind = job.kindValue
        status = job.statusValue
        createdAt = job.createdAt
        finishedAt = job.finishedAt
        expiresAt = job.expiresAt
        errorCode = job.errorCode
        if job.statusValue.isFinished, let key = job.resultEncapsulatedKey, let ct = job.resultCiphertext {
            result = SealedResult(encapsulatedKey: key, ciphertext: ct)
        }
    }
}

/// The validated, resolved work of a job. Lives only in memory.
enum JobWork: Sendable {
    case understand(Stages.UnderstandInput)
    case render(Stages.RenderInput, toneAuto: Bool, speech: SpeechPlan?)
}

struct SpeechPlan: Sendable {
    var voice: RenderResultBody.VoiceUsed
    var provider: any SpeechProvider
}

enum JobService {
    // MARK: Validation

    static func language(_ code: String, _ field: String) throws -> any LanguageProfile {
        do { return try Languages.require(code) } catch {
            throw APIError(.badRequest, "unsupported_language", "\(field): \(error.message)")
        }
    }

    static func check(_ text: String?, max: Int, _ field: String) throws {
        if let text, text.count > max { throw APIError.invalid("\(field) is longer than \(max) characters.") }
    }

    static func checkProfile(_ contact: ContactProfile?, history: [HistoryEntry]?, limits: ServerConfig.Limits) throws {
        if let c = contact {
            for (value, field) in [
                (c.name, "contact.name"), (c.lang, "contact.lang"), (c.relationship, "contact.relationship"),
                (c.origin, "contact.origin"), (c.notes, "contact.notes"),
            ] {
                try check(value, max: limits.maxProfileFieldCharacters, field)
            }
        }
        let history = history ?? []
        if history.count > limits.maxHistoryEntries {
            throw APIError.invalid("history has more than \(limits.maxHistoryEntries) entries.")
        }
        for (i, h) in history.enumerated() {
            try check(h.said, max: limits.maxTextCharacters, "history.\(i).said")
            try check(h.sent, max: limits.maxTextCharacters, "history.\(i).sent")
            try check(h.gist, max: limits.maxTextCharacters, "history.\(i).gist")
        }
    }

    static func settings(_ owner: OwnerProfile) -> Settings {
        var s = Settings.defaults
        s.ownerLang = owner.lang
        s.ownerGender = owner.gender
        return s
    }

    /// Validates the request and resolves it into work. Throws `APIError` with a stable code.
    static func prepare(_ body: CreateJobRequest, device: DeviceRecord, ctx: NuanContext, on db: any Database) async throws -> JobWork {
        let limits = ctx.config.limits
        switch body.kind {
        case .understand:
            guard let input = body.understand, body.render == nil else {
                throw APIError.invalid("A job of kind understand needs `understand` (and no `render`).")
            }
            let owner = try language(input.owner.lang, "owner.lang")
            let source = try language(input.sourceLang, "sourceLang")
            let target = try language(input.targetLang, "targetLang")
            try check(input.text, max: limits.maxTextCharacters, "text")
            try checkProfile(input.contact, history: input.history, limits: limits)
            let text = input.text.map(JSString.trim).flatMap { $0.isEmpty ? nil : $0 }
            var audio: AudioInput?
            if let upload = input.audio {
                audio = try checkAudio(upload, limits: limits)
            }
            if audio == nil && text == nil { throw APIError.invalid("Provide text or audio.") }
            return .understand(
                Stages.UnderstandInput(
                    direction: input.direction, settings: settings(input.owner), source: source, owner: owner, target: target,
                    contact: input.contact?.contact, history: input.history ?? [], text: text, audio: audio,
                    smart: input.smart ?? false))
        case .render:
            guard let input = body.render, body.understand == nil else {
                throw APIError.invalid("A job of kind render needs `render` (and no `understand`).")
            }
            let owner = try language(input.owner.lang, "owner.lang")
            let target = try language(input.targetLang, "targetLang")
            try checkProfile(input.contact, history: input.history, limits: limits)
            let issues = Intent.issues(in: try JSONValue(encoding: input.intent))
            if !issues.isEmpty {
                throw APIError(
                    .badRequest, "invalid_intent",
                    issues.prefix(5).map { "\($0.path.isEmpty ? "intent" : "intent." + $0.path.joined(separator: ".")): \($0.message)" }
                        .joined(separator: "; "))
            }
            for text in [input.intent.transcript, input.intent.gist, input.intent.literalTranslation] {
                try check(text, max: limits.maxTextCharacters * 2, "intent")
            }
            let choice = input.tone ?? .auto
            let tone = choice.resolved(suggested: input.intent.suggestedTone)
            var plan: SpeechPlan?
            if let speech = input.speech {
                plan = try await speechPlan(speech, device: device, ctx: ctx, on: db)
            }
            let contact = input.contact?.contact
            return .render(
                Stages.RenderInput(
                    intent: input.intent, settings: settings(input.owner), owner: owner, target: target, contact: contact,
                    history: input.history ?? [], tone: tone, register: input.register,
                    speakerGender: input.direction == .reply ? input.owner.gender : input.intent.speakerGender,
                    recipientName: input.direction == .reply ? contact?.name : nil, voice: speech(input.speech),
                    smart: input.smart ?? false),
                toneAuto: choice == .auto, speech: plan)
        }
    }

    private static func speech(_ choice: VoiceChoice?) -> String { choice?.voiceId ?? "" }

    static func checkAudio(_ upload: AudioUpload, limits: ServerConfig.Limits) throws -> AudioInput {
        guard let format = AudioProbe.format(mimeType: upload.mimeType) else {
            throw APIError(
                .unsupportedMediaType, "unsupported_audio", "Send audio as audio/mp4 (m4a), audio/ogg (Opus) or audio/wav.")
        }
        guard RequestLimits.audioFits(byteCount: upload.data.count) else {
            throw APIError(.payloadTooLarge, "audio_too_large", "The audio is too large (over 20 MB). Send a shorter recording.")
        }
        guard let seconds = AudioProbe.duration(upload.data, format: format) else {
            throw APIError(.badRequest, "audio_unreadable", "The audio could not be read as \(format.rawValue).")
        }
        guard seconds <= limits.maxAudioSeconds else {
            throw APIError(
                .payloadTooLarge, "audio_too_long", "The audio is longer than \(Int(limits.maxAudioSeconds / 60)) minutes.")
        }
        return AudioInput(data: upload.data, mimeType: format.mimeType)
    }

    /// The voice, if this device may use it and its provider is configured.
    static func speechPlan(_ choice: VoiceChoice, device: DeviceRecord, ctx: NuanContext, on db: any Database) async throws -> SpeechPlan {
        guard let voice = try await VoiceService.allowedVoice(choice.provider, choice.voiceId, device: device, ctx: ctx, on: db)
        else {
            throw APIError(.forbidden, "voice_not_allowed", "This voice is not available to this device.")
        }
        guard let provider = ctx.providers.speech[choice.provider] else {
            throw APIError(.serviceUnavailable, "speech_unavailable", "Speech with \(choice.provider.displayName) is not available.")
        }
        return SpeechPlan(
            voice: .init(provider: choice.provider, voiceId: choice.voiceId, label: "\(voice.label) · \(choice.provider.displayName)"),
            provider: provider)
    }

    static func normalizedClientID(_ id: String) throws -> String {
        guard let uuid = UUID(uuidString: id) else { throw APIError.invalid("id must be a UUID.") }
        return uuid.uuidString.lowercased()
    }

    static func find(clientID: String, device: UUID, on db: any Database) async throws -> JobRecord? {
        try await JobRecord.query(on: db).filter(\.$deviceID == device).filter(\.$clientID == clientID).first()
    }

    // MARK: Routes

    /// `POST /v1/jobs`: 202 with a new job, 200 with the existing one for a known id.
    static func create(_ req: Request) async throws -> Response {
        let ctx = req.nuan
        let device = try req.device
        let deviceID = try req.deviceID
        let body = try req.content.decode(CreateJobRequest.self)
        let clientID = try normalizedClientID(body.id)

        if let existing = try await find(clientID: clientID, device: deviceID, on: req.db) {
            return try respond(existing, status: .ok)
        }
        let now = ctx.clock()
        let limits = ctx.config.limits
        if let wait = await ctx.limiter.hit("jobs:\(deviceID)", limit: limits.jobsPerMinute, per: 60, now: now) {
            ctx.log.log(.notice, .rateLimited, [.device: .id(deviceID), .code: .code("jobs_per_minute")])
            throw APIError.rateLimited(retryAfter: wait)
        }
        let today = try await JobRecord.query(on: req.db)
            .filter(\.$deviceID == deviceID).filter(\.$createdAt >= now.addingTimeInterval(-86_400)).count()
        if today >= limits.jobsPerDay {
            ctx.log.log(.notice, .rateLimited, [.device: .id(deviceID), .code: .code("jobs_per_day")])
            throw APIError.rateLimited(retryAfter: 3600)
        }

        let work = try await prepare(body, device: device, ctx: ctx, on: req.db)
        let estimate = ctx.config.plans.estimateUSD[body.kind.rawValue] ?? 0
        if let allowance = try await Allowance.status(device, config: ctx.config, on: req.db, now: now),
            allowance.spentUSD + allowance.heldUSD + estimate > allowance.limitUSD
        {
            throw APIError(.paymentRequired, "allowance_exhausted", "This device has used its allowance for now.")
        }

        switch await ctx.runner.reserve(device: deviceID, perDevice: limits.maxConcurrentJobsPerDevice, total: limits.maxRunningJobs) {
        case .ok: break
        case .deviceBusy:
            throw APIError(.tooManyRequests, "too_many_jobs", "At most \(limits.maxConcurrentJobsPerDevice) jobs can run at once.")
        case .serverBusy:
            throw APIError(.serviceUnavailable, "server_busy", "The server is busy. Try again shortly.")
        }
        let job = JobRecord(deviceID: deviceID, clientID: clientID, kind: body.kind, createdAt: now, estimateUSD: estimate)
        do {
            try await job.create(on: req.db)
        } catch let error where (error as? any DatabaseError)?.isConstraintFailure == true {
            // The same id was submitted twice at once: answer with the job the other request created.
            await ctx.runner.release(device: deviceID)
            guard let existing = try await find(clientID: clientID, device: deviceID, on: req.db) else { throw error }
            return try respond(existing, status: .ok)
        } catch {
            await ctx.runner.release(device: deviceID)
            throw error
        }
        let jobID = try job.requireID()
        ctx.log.log(.info, .jobCreated, [.device: .id(deviceID), .job: .id(jobID), .kind: .code(body.kind.rawValue)])
        let db = req.application.db
        let encryptionKey = device.encryptionKey
        let kind = body.kind
        await ctx.runner.launch(job: jobID, device: deviceID) {
            await execute(
                jobID: jobID, clientID: clientID, deviceID: deviceID, kind: kind, encryptionKey: encryptionKey, work: work,
                ctx: ctx, db: db)
        }
        return try respond(job, status: .accepted)
    }

    static func respond(_ job: JobRecord, status: HTTPResponseStatus) throws -> Response {
        let response = Response(status: status)
        try response.content.encode(JobView(job))
        return response
    }

    /// `GET /v1/jobs/:id?wait=<seconds>`.
    static func get(_ req: Request) async throws -> JobView {
        let ctx = req.nuan
        let deviceID = try req.deviceID
        let clientID = try normalizedClientID(req.parameters.get("id") ?? "")
        guard var job = try await find(clientID: clientID, device: deviceID, on: req.db) else { throw APIError.notFound }
        let wait = min(max(req.query[Int.self, at: "wait"] ?? 0, 0), ctx.config.limits.longPollMaxSeconds)
        if job.statusValue == .running, wait > 0, let id = job.id {
            await ctx.runner.wait(for: id, timeout: .seconds(wait))
            job = try await find(clientID: clientID, device: deviceID, on: req.db) ?? job
        }
        return JobView(job)
    }

    /// `POST /v1/jobs/:id/ack`: deletes the result.
    static func ack(_ req: Request) async throws -> HTTPStatus {
        let deviceID = try req.deviceID
        let clientID = try normalizedClientID(req.parameters.get("id") ?? "")
        guard let job = try await find(clientID: clientID, device: deviceID, on: req.db) else { throw APIError.notFound }
        switch job.statusValue {
        case .running:
            throw APIError(.conflict, "job_running", "The job has not finished.")
        case .succeeded, .failed:
            job.status = JobStatus.acknowledged.rawValue
            job.resultEncapsulatedKey = nil
            job.resultCiphertext = nil
            try await job.save(on: req.db)
        case .lost, .expired, .acknowledged:
            break
        }
        return .noContent
    }

    // MARK: Execution

    static func execute(
        jobID: UUID, clientID: String, deviceID: UUID, kind: JobKind, encryptionKey: Data, work: JobWork, ctx: NuanContext,
        db: any Database
    ) async {
        let start = ContinuousClock.now
        let sink = UsageSink(db: db, prices: ctx.prices, owner: .init(deviceID: deviceID, jobID: jobID, kind: kind.rawValue), log: ctx.log)
        let recorder = UsageRecorder(onRecord: { sink.add($0) })
        var envelope: ResultEnvelope
        var status = JobStatus.succeeded
        var errorCode: String?
        do {
            envelope = try await ProviderUsage.$recorder.withValue(recorder) { try await perform(work, ctx: ctx) }
        } catch {
            await sink.flush()
            // Shutting down: the job stays "running" and is marked lost at the next start.
            if isCancellationError(error) { return }
            let (code, message) = classify(error)
            envelope = ResultEnvelope(kind: "error", error: .init(code: code, message: message))
            status = .failed
            errorCode = code
        }
        await sink.flush()
        let calls = recorder.calls
        let cost = calls.compactMap { ctx.prices.cost(of: $0) }.reduce(0, +)
        let now = ctx.clock()
        do {
            guard let job = try await JobRecord.find(jobID, on: db) else { return }
            let plaintext = try JSONEncoder().encode(envelope)
            let sealed = try DeviceCrypto.seal(plaintext, to: encryptionKey, clientJobID: clientID)
            job.status = status.rawValue
            job.errorCode = errorCode
            job.finishedAt = now
            job.expiresAt = now.addingTimeInterval(ctx.config.resultTTLHours * 3600)
            job.resultEncapsulatedKey = sealed.encapsulatedKey
            job.resultCiphertext = sealed.ciphertext
            job.costUSD = cost
            job.providerCalls = calls.count
            job.milliseconds = milliseconds(since: start)
            try await job.save(on: db)
            ctx.log.log(.info, .jobFinished, [
                .device: .id(deviceID), .job: .id(jobID), .kind: .code(kind.rawValue), .status: .code(status.rawValue),
                .code: .code(errorCode ?? "none"), .count: .int(calls.count), .cost: .double(cost), .ms: .int(job.milliseconds),
            ])
        } catch {
            ctx.log.log(.error, .jobFinished, [.job: .id(jobID), .status: .code("store_failed")])
        }
    }

    static func perform(_ work: JobWork, ctx: NuanContext) async throws -> ResultEnvelope {
        let stages = Stages(reasoning: ctx.providers.reasoning, options: ctx.config.stageOptions)
        switch work {
        case .understand(let input):
            let intent = try await stages.understand(input)
            return ResultEnvelope(kind: "understand", intent: intent)
        case .render(let input, let toneAuto, let plan):
            let (text, speech) = try await stages.render(input, speech: plan?.provider)
            let body = RenderResultBody(
                targetLang: input.target.code, tone: input.tone, toneAuto: toneAuto, register: input.register, text: text.text,
                textForSpeech: text.textForSpeech, romanization: text.romanization, backTranslation: text.backTranslation,
                driftNotes: text.driftNotes, choices: text.choices, alternates: text.alternates, audioError: speech.error,
                voice: speech.wav != nil ? plan?.voice : nil)
            let audio = speech.wav.map { AudioResult(mimeType: "audio/wav", seconds: WAV.durationSeconds($0), data: $0) }
            return ResultEnvelope(kind: "render", render: body, audio: audio)
        }
    }

    /// A stable code and the wording for the phone (which only the phone can read).
    static func classify(_ error: any Error) -> (code: String, message: String) {
        if let p = error as? ProviderError {
            switch p.message {
            case GeminiMessages.missingKey, GeminiMessages.rejectedKey:
                return ("server_misconfigured", "The server can't reach the translation service right now. Try again later.")
            case GeminiMessages.tooLarge:
                return ("input_too_large", p.message)
            default:
                if p.message.hasPrefix("The model returned an invalid") { return ("invalid_output", p.message) }
                return (p.retryable ? "provider_unavailable" : "provider_error", p.message)
            }
        }
        return ("internal_error", "Something went wrong on the server.")
    }

    // MARK: Housekeeping

    /// At start: jobs left "running" by a previous process can never finish. Marks them lost.
    static func markInterruptedJobsLost(on db: any Database, now: Date, log: SafeLog) async throws {
        let running = try await JobRecord.query(on: db).filter(\.$status == JobStatus.running.rawValue).all()
        for job in running {
            job.status = JobStatus.lost.rawValue
            job.errorCode = "server_restarted"
            job.finishedAt = now
            try await job.save(on: db)
        }
        if !running.isEmpty { log.log(.warning, .jobsLost, [.count: .int(running.count)]) }
    }

    /// Deletes unacknowledged results past their time limit, and expired sessions and challenges.
    @discardableResult
    static func sweep(on db: any Database, now: Date, log: SafeLog) async throws -> Int {
        let expired = try await JobRecord.query(on: db)
            .group(.or) { $0.filter(\.$status == JobStatus.succeeded.rawValue).filter(\.$status == JobStatus.failed.rawValue) }
            .filter(\.$expiresAt < now)
            .all()
        for job in expired {
            job.status = JobStatus.expired.rawValue
            job.resultEncapsulatedKey = nil
            job.resultCiphertext = nil
            try await job.save(on: db)
        }
        try await DeviceSessionRecord.query(on: db).filter(\.$expiresAt < now).delete()
        try await ChallengeRecord.query(on: db).filter(\.$expiresAt < now).delete()
        log.log(.info, .sweep, [.count: .int(expired.count)])
        return expired.count
    }
}
