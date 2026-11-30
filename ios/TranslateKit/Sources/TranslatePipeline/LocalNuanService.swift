import Foundation
import Synchronization
import TranslateCore
import TranslateServerClient
import TranslateStages

/// Nuan's server in process: the same jobs (understand, render with speech), run with the shared
/// stage logic on the given providers, kept in memory. Used by tests, previews and the app's
/// `-UseFakeProviders` mode (with `FakeReasoning` and `FakeSpeech`), so nothing leaves the phone.
///
/// Like the real server, a job keeps running when the phone stops polling (cancelling the
/// pipeline's work does not cancel it), creating a job twice with one id returns the first one,
/// and results wait until acknowledged. Test hooks simulate a lost job, a server that forgot
/// everything, and refused requests.
public final class LocalNuanService: NuanService {
    public static let fakeDeviceId = "0F4CE000-0000-4000-8000-00000000F4CE"

    struct Entry {
        var kind: JobKind
        var status: JobStatus
        var createdAt: Date
        var finishedAt: Date?
        var result: JobResult?
        var task: Task<Void, Never>?
    }

    private struct State {
        var jobs: [String: Entry] = [:]
        var createRequests: [JobRequest] = []
        var acknowledged: [String] = []
        var sampleRequests: [String] = []
        var refusals: [ServerError] = []
        var unreachable = false
        var status: DeviceStatus
    }

    private let state: Mutex<State>
    let stages: Stages
    let speech: [ServerVoiceProvider: any SpeechProvider]
    let catalog: VoiceCatalogResponse
    let clock: @Sendable () -> Date

    /// - Parameters:
    ///   - reasoning: runs every model call.
    ///   - speech: Gemini voices.
    ///   - elevenLabsSpeech: ElevenLabs voices (nil: none in the catalog).
    public init(
        reasoning: any ReasoningProvider,
        speech: any SpeechProvider,
        elevenLabsSpeech: (any SpeechProvider)? = nil,
        options: StageOptions = StageOptions(),
        catalog: VoiceCatalogResponse? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        stages = Stages(reasoning: reasoning, options: options)
        var providers: [ServerVoiceProvider: any SpeechProvider] = [.gemini: speech]
        if let elevenLabsSpeech { providers[.elevenlabs] = elevenLabsSpeech }
        self.speech = providers
        self.catalog = catalog ?? Self.sampleCatalog(elevenLabs: elevenLabsSpeech != nil)
        self.clock = clock
        state = Mutex(
            State(
                status: DeviceStatus(
                    deviceId: Self.fakeDeviceId, plan: "standard",
                    allowance: .init(limitUSD: 1, spentUSD: 0.12, heldUSD: 0, period: "month", periodStart: Date(timeIntervalSince1970: 1_793_491_200)),
                    limits: .init())))
    }

    /// Every Gemini voice the app knows, and two ElevenLabs voices plus one granted to this device.
    public static func sampleCatalog(elevenLabs: Bool = true) -> VoiceCatalogResponse {
        var voices = Voices.all.map { v -> ServerVoice in
            let parts = v.label.components(separatedBy: " — ")
            let description = parts.count > 1 ? parts[1].components(separatedBy: " (").first : nil
            return ServerVoice(
                provider: .gemini, voiceId: v.id, label: v.id, description: description, sound: v.sound.rawValue,
                samples: samples(.gemini, v.id))
        }
        if elevenLabs {
            voices += [
                ServerVoice(
                    provider: .elevenlabs, voiceId: "CwhRBWXzGAHq8TQ4Fs17", label: "Roger", description: "laid-back", sound: "male",
                    samples: samples(.elevenlabs, "CwhRBWXzGAHq8TQ4Fs17")),
                ServerVoice(
                    provider: .elevenlabs, voiceId: "cgSgspJ2msm6clMCkdW9", label: "Jessica", description: "playful, warm",
                    sound: "female", samples: samples(.elevenlabs, "cgSgspJ2msm6clMCkdW9")),
                ServerVoice(provider: .elevenlabs, voiceId: "FakeOwnVoice00000001", label: "My voice", granted: true, samples: [:]),
            ]
        }
        return VoiceCatalogResponse(
            languages: Languages.all.map { .init(code: $0.code, name: $0.name, nativeName: $0.nativeName) },
            defaultVoice: VoiceChoice(provider: .gemini, voiceId: Voices.defaultVoice), voices: voices)
    }

    static func samples(_ p: ServerVoiceProvider, _ id: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Languages.all.map { ($0.code, "/v1/voices/\(p.rawValue)/\(id)/samples/\($0.code)") })
    }

    // MARK: Test hooks

    /// Every create request received, repeats included, in order.
    public var createRequests: [JobRequest] { state.withLock { $0.createRequests } }
    /// Ids of jobs actually created (repeats of a known id excluded).
    public var createdJobIds: [String] { state.withLock { Array($0.jobs.keys) } }
    public var acknowledged: [String] { state.withLock { $0.acknowledged } }
    public var sampleRequests: [String] { state.withLock { $0.sampleRequests } }

    /// The next creates answer these errors, in order (no job is created).
    public func refuseNextCreates(_ errors: ServerError...) {
        state.withLock { $0.refusals.append(contentsOf: errors) }
    }

    /// While true every call fails as if the server could not be reached.
    public var unreachable: Bool {
        get { state.withLock { $0.unreachable } }
        set { state.withLock { $0.unreachable = newValue } }
    }

    /// The server restarted while the job ran: it stops and reads `lost`.
    public func markLost(_ id: String) {
        let task = state.withLock { s -> Task<Void, Never>? in
            guard var e = s.jobs[id.lowercased()] else { return nil }
            let t = e.task
            e.task = nil
            e.status = .lost
            e.result = nil
            e.finishedAt = clock()
            s.jobs[id.lowercased()] = e
            return t
        }
        task?.cancel()
    }

    /// The server lost its database: every job is unknown.
    public func forgetAllJobs() {
        let tasks = state.withLock { s -> [Task<Void, Never>] in
            let t = s.jobs.values.compactMap(\.task)
            s.jobs = [:]
            return t
        }
        for t in tasks { t.cancel() }
    }

    /// The status of a job, nil when unknown.
    public func status(of id: String) -> JobStatus? { state.withLock { $0.jobs[id.lowercased()]?.status } }

    /// Waits until no job runs.
    public func settleJobs() async {
        while let task = state.withLock({ $0.jobs.values.compactMap(\.task).first }) {
            await task.value
        }
    }

    public func setStatus(_ status: DeviceStatus) { state.withLock { $0.status = status } }

    // MARK: NuanService

    public func deviceId() async throws -> String {
        try check()
        return state.withLock { $0.status.deviceId }
    }

    public func status() async throws -> DeviceStatus {
        try check()
        return state.withLock { $0.status }
    }

    public func voices() async throws -> VoiceCatalogResponse {
        try check()
        return catalog
    }

    /// A pre-made tone (never a provider call, as on the server).
    public func sample(path: String) async throws -> Data {
        try check()
        state.withLock { $0.sampleRequests.append(path) }
        guard catalog.voices.contains(where: { $0.samples.values.contains(path) }) else {
            throw ServerError(code: "sample_missing", message: ServerMessages.sampleMissing, status: 404)
        }
        return FakeSpeech.sampleWAV(seconds: 1, frequency: 440)
    }

    public func createJob(_ request: JobRequest) async throws -> JobView {
        try check()
        let id = request.id.lowercased()
        let refusal = state.withLock { s -> ServerError? in
            s.createRequests.append(request)
            if s.jobs[id] != nil { return nil }
            return s.refusals.isEmpty ? nil : s.refusals.removeFirst()
        }
        if let refusal { throw refusal }
        if let existing = state.withLock({ $0.jobs[id] }) { return view(id, existing) }
        let work = try prepare(request)
        let now = clock()
        let entry: Entry = state.withLock { s in
            if let existing = s.jobs[id] { return existing }
            let task = Task { [weak self] in
                let result = await work()
                self?.finish(id, result)
            }
            let e = Entry(kind: request.kind, status: .running, createdAt: now, task: task)
            s.jobs[id] = e
            return e
        }
        return view(id, entry)
    }

    public func job(_ id: String, wait: Int) async throws -> JobView {
        try check()
        let key = id.lowercased()
        let deadline = ContinuousClock.now + .seconds(max(0, wait))
        while true {
            // A connection that drops during a long poll ends it.
            try check()
            guard let entry = state.withLock({ $0.jobs[key] }) else {
                throw ServerError(code: "not_found", message: "No such job.", status: 404)
            }
            if entry.status != .running || ContinuousClock.now >= deadline { return view(key, entry) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    public func acknowledge(_ id: String) async throws {
        try check()
        let key = id.lowercased()
        try state.withLock { s in
            guard var e = s.jobs[key] else { throw ServerError(code: "not_found", message: "No such job.", status: 404) }
            if e.status == .running { throw ServerError(code: "job_running", message: "The job has not finished.", status: 409) }
            if e.status.hasResult {
                e.status = .acknowledged
                e.result = nil
                s.jobs[key] = e
            }
            s.acknowledged.append(key)
        }
    }

    public func open(_ job: JobView) throws -> JobResult {
        guard job.status.hasResult, let result = state.withLock({ $0.jobs[job.id.lowercased()]?.result }) else {
            throw ServerError.badResponse("no result")
        }
        return result
    }

    // MARK: Internals

    private func check() throws {
        if unreachable { throw ServerError.unreachable("local service set unreachable") }
    }

    private func view(_ id: String, _ e: Entry) -> JobView {
        JobView(
            id: id, kind: e.kind, status: e.status, createdAt: e.createdAt, finishedAt: e.finishedAt,
            expiresAt: e.finishedAt?.addingTimeInterval(86_400), errorCode: e.status == .failed ? e.result?.error?.code : nil,
            result: e.status.hasResult ? JobView.SealedResult(encapsulatedKey: Data(), ciphertext: Data()) : nil)
    }

    private func finish(_ id: String, _ result: JobResult?) {
        state.withLock { s in
            guard var e = s.jobs[id], e.status == .running, let result else { return }
            e.task = nil
            e.result = result
            e.status = result.kind == "error" ? .failed : .succeeded
            e.finishedAt = clock()
            s.jobs[id] = e
        }
    }

    /// Validates like the server and returns the work. Nil result: cancelled (lost).
    private func prepare(_ request: JobRequest) throws -> @Sendable () async -> JobResult? {
        func language(_ code: String) throws -> any LanguageProfile {
            do { return try Languages.require(code) } catch {
                throw ServerError(code: "unsupported_language", message: error.message, status: 400)
            }
        }
        func settings(_ owner: OwnerProfile) -> Settings {
            var s = Settings.defaults
            s.ownerLang = owner.lang
            s.ownerGender = owner.gender
            return s
        }
        func contact(_ p: ContactProfile?) -> Contact? {
            p.map {
                Contact(
                    id: "contact", name: $0.name, lang: $0.lang, gender: $0.gender, relativeAge: $0.relativeAge,
                    relationship: $0.relationship ?? "", origin: $0.origin ?? "", defaultRegister: .casual, notes: $0.notes ?? "")
            }
        }
        let stages = self.stages
        switch request.kind {
        case .understand:
            guard let input = request.understand else { throw ServerError(code: "invalid_request", message: "understand missing", status: 400) }
            let owner = try language(input.owner.lang)
            let source = try language(input.sourceLang)
            let target = try language(input.targetLang)
            let text = input.text.map(JSString.trim).flatMap { $0.isEmpty ? nil : $0 }
            let audio = input.audio.map { AudioInput(data: $0.data, mimeType: $0.mimeType) }
            if text == nil, audio == nil { throw ServerError(code: "invalid_request", message: "Provide text or audio.", status: 400) }
            let work = Stages.UnderstandInput(
                direction: input.direction, settings: settings(input.owner), source: source, owner: owner, target: target,
                contact: contact(input.contact), history: input.history ?? [], text: text, audio: audio, smart: input.smart ?? false)
            return {
                do {
                    return JobResult(kind: "understand", intent: try await stages.understand(work))
                } catch {
                    return Self.failure(error)
                }
            }
        case .render:
            guard let input = request.render else { throw ServerError(code: "invalid_request", message: "render missing", status: 400) }
            let owner = try language(input.owner.lang)
            let target = try language(input.targetLang)
            if !Intent.issues(in: try JSONValue(encoding: input.intent)).isEmpty {
                throw ServerError(code: "invalid_intent", message: "The intent is not valid.", status: 400)
            }
            var plan: (provider: any SpeechProvider, voice: RenderResult.VoiceUsed)?
            if let choice = input.speech {
                guard let voice = catalog.voices.first(where: { $0.provider == choice.provider && $0.voiceId == choice.voiceId }) else {
                    throw ServerError(code: "voice_not_allowed", message: "This voice is not available to this device.", status: 403)
                }
                guard let provider = speech[choice.provider] else {
                    throw ServerError(code: "speech_unavailable", message: "Speech is not available.", status: 503)
                }
                plan = (provider, .init(provider: choice.provider, voiceId: choice.voiceId, label: "\(voice.label) · \(choice.provider.displayName)"))
            }
            let choice = input.tone ?? .auto
            let tone = choice.resolved(suggested: input.intent.suggestedTone)
            let c = contact(input.contact)
            let work = Stages.RenderInput(
                intent: input.intent, settings: settings(input.owner), owner: owner, target: target, contact: c,
                history: input.history ?? [], tone: tone, register: input.register,
                speakerGender: input.direction == .reply ? input.owner.gender : input.intent.speakerGender,
                recipientName: input.direction == .reply ? c?.name : nil, voice: input.speech?.voiceId ?? "", smart: input.smart ?? false)
            let toneAuto = choice == .auto
            let plannedVoice = plan
            return {
                do {
                    let (text, spoken) = try await stages.render(work, speech: plannedVoice?.provider)
                    let body = RenderResult(
                        targetLang: target.code, tone: tone, toneAuto: toneAuto, register: input.register, text: text.text,
                        textForSpeech: text.textForSpeech, romanization: text.romanization, backTranslation: text.backTranslation,
                        driftNotes: text.driftNotes, choices: text.choices, alternates: text.alternates, audioError: spoken.error,
                        voice: spoken.wav != nil ? plannedVoice?.voice : nil)
                    let audio = spoken.wav.map { AudioResult(mimeType: "audio/wav", seconds: nil, data: $0) }
                    return JobResult(kind: "render", render: body, audio: audio)
                } catch {
                    return Self.failure(error)
                }
            }
        }
    }

    /// Like the server's classification; nil when cancelled (the job was marked lost).
    static func failure(_ error: any Error) -> JobResult? {
        if isCancellationError(error) { return nil }
        let message = stageMessage(error)
        let code: String
        if let p = error as? ProviderError {
            code = p.message.hasPrefix("The model returned an invalid") ? "invalid_output" : (p.retryable ? "provider_unavailable" : "provider_error")
        } else {
            code = "internal_error"
        }
        return JobResult(kind: "error", error: .init(code: code, message: message))
    }
}
