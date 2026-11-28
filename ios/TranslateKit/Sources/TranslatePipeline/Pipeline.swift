import Foundation
import Synchronization
import TranslateCore
import TranslateElevenLabs
import TranslateGemini
import TranslateMedia
import TranslateStore

/// Tunables (defaults are the server's and PLAN.md's values).
public struct PipelineOptions: Sendable, Equatable {
    /// Leave a message resumable instead of failing it when the network is offline (the share
    /// extension: "The message is saved; it will finish when you open Between").
    public var deferWhenOffline: Bool
    /// Messages of prompt history (server `HISTORY_SIZE`).
    public var historySize: Int
    /// Rough guard for the TTS input limit, in UTF-16 units (server `MAX_TTS_CHARS`).
    public var maxSpeechCharacters: Int
    public var maxConcurrentJobs: Int
    public var lease: LeaseTiming
    /// `recover()` re-enqueues a message while its `resumeCount` is below this.
    public var maxResumes: Int
    /// `runRetentionSweep()` runs at most this often unless forced.
    public var retentionInterval: TimeInterval

    public init(
        deferWhenOffline: Bool = false,
        historySize: Int = 6,
        maxSpeechCharacters: Int = 4000,
        maxConcurrentJobs: Int = 3,
        lease: LeaseTiming = .standard,
        maxResumes: Int = 2,
        retentionInterval: TimeInterval = 3600
    ) {
        self.deferWhenOffline = deferWhenOffline
        self.historySize = historySize
        self.maxSpeechCharacters = maxSpeechCharacters
        self.maxConcurrentJobs = maxConcurrentJobs
        self.lease = lease
        self.maxResumes = maxResumes
        self.retentionInterval = retentionInterval
    }
}

/// What `recover()` did.
public struct RecoveryReport: Sendable, Equatable {
    /// Re-enqueued (their `resumeCount` was incremented).
    public var resumed: [String] = []
    /// Marked failed ("Interrupted before it finished. Tap Try again." or the original is gone).
    public var failed: [String] = []

    public init(resumed: [String] = [], failed: [String] = []) {
        self.resumed = resumed
        self.failed = failed
    }
}

/// The message pipeline (port of server/src/pipeline/index.ts) plus the user actions the UI calls.
///
/// One job per message runs, in order: ingest when `pendingInputPath` is set, understand while the
/// status is still in flight, render when `pendingRenderJSON` is set. Every stage writes its result
/// before the next starts, so running a message again continues where it stopped; a render row is
/// inserted together with clearing the request (`completeRender`), so renders never duplicate.
public final class Pipeline: Sendable {
    public let database: AppDatabase
    public let media: MediaStore
    public let paths: AppPaths
    public let reasoning: any ReasoningProvider
    public let speech: any SpeechProvider
    /// "app" or "ext:<uuid>": the lease owner of this process.
    public let owner: String
    public let clock: @Sendable () -> Date
    public let options: PipelineOptions
    /// Runs the jobs (at most 3 at once, one per message).
    public let runner: JobRunner

    private struct State {
        var smart: [String: Bool] = [:]
        var voiceSamples: [String: Task<URL, any Error>] = [:]
        var cards: [String: Task<MediaStore.Resolved?, any Error>] = [:]
        var lastSweep: Date?
    }

    private let state = Mutex(State())

    public init(
        database: AppDatabase,
        paths: AppPaths,
        media: MediaStore? = nil,
        reasoning: any ReasoningProvider,
        speech: any SpeechProvider,
        owner: String = "app",
        clock: @escaping @Sendable () -> Date = { Date() },
        options: PipelineOptions = PipelineOptions(),
        background: any BackgroundActivity = NoBackgroundActivity()
    ) {
        let box = WeakBox<Pipeline>()
        self.database = database
        self.paths = paths
        self.media = media ?? MediaStore(paths: paths, db: database)
        self.reasoning = reasoning
        self.speech = speech
        self.owner = owner
        self.clock = clock
        self.options = options
        self.runner = JobRunner(
            database: database, owner: owner, maxConcurrent: options.maxConcurrentJobs, timing: options.lease,
            clock: clock, background: background,
            title: { id in box.value?.jobTitle(id) ?? "Translating a message" },
            work: { id, context in
                guard let pipeline = box.value else { return .skipped }
                return try await pipeline.process(id, context)
            })
        box.value = self
    }

    // MARK: - Actions

    /// Creates a message and starts its job (server POST /api/messages).
    ///
    /// - Parameters:
    ///   - input: direction, optional languages (derived like the server), person, text and, for
    ///     replies, tone / formality / audio (resolved at render time).
    ///   - file: audio or video to translate. A file inside `paths.inbox` is taken over (and deleted
    ///     when creation fails); a file elsewhere is copied into Inbox first.
    /// - Throws: `PipelineError` (`.invalid`) or `MediaError` with the server's wording, before
    ///   anything is stored.
    @discardableResult
    public func createMessage(_ input: CreateMessageInput, file: URL? = nil) async throws -> Message {
        var inboxFile: URL?
        do {
            if let file { inboxFile = try adoptIntoInbox(file) }
            let settings = try database.settings.get()
            var contact: Contact?
            if let contactId = input.contactId {
                guard let c = try database.contacts.get(contactId) else {
                    throw PipelineError(.invalid, PipelineMessages.unknownContact)
                }
                contact = c
            }
            let langs = Defaults.langs(
                direction: input.direction, settings: settings, contactLang: contact?.lang,
                sourceLang: input.sourceLang, targetLang: input.targetLang)
            do {
                _ = try Languages.require(langs.sourceLang)
                _ = try Languages.require(langs.targetLang)
            } catch {
                throw PipelineError(.invalid, error.message)
            }
            let trimmed = JSString.trim(input.text ?? "")
            let text: String? = trimmed.isEmpty ? nil : trimmed
            var kind = InputKind.text
            if let inboxFile {
                let info = try await MediaProbe.probe(inboxFile)
                try info.requireAudio()
                kind = info.hasVideo ? .video : .audio
            } else if text == nil {
                throw PipelineError(.invalid, PipelineMessages.nothingToCreate)
            }
            // Replies always render once the intent is ready; tone, register and audio resolve at render time.
            let pending: PendingRender? =
                input.direction == .reply
                ? PendingRender(
                    RenderRequest(
                        targetLang: langs.targetLang, tone: Defaults.tone(requested: input.tone),
                        register: input.register, wantAudio: input.wantAudio, smart: false),
                    auto: true)
                : nil
            let created = try database.messages.create(
                NewMessage(
                    contactId: contact?.id, direction: input.direction, sourceLang: langs.sourceLang,
                    targetLang: langs.targetLang, inputKind: kind, inputText: text,
                    pendingInputPath: inboxFile.flatMap { paths.relativePath(of: $0) },
                    pendingRender: pending?.request))
            if let pending {
                _ = try database.messages.update(created.id) { $0.pendingRenderJSON = pending.json }
            }
            await runner.enqueue(created.id)
            return try database.messages.get(created.id) ?? created
        } catch {
            if let inboxFile { try? FileManager.default.removeItem(at: inboxFile) }
            throw error
        }
    }

    /// Runs stage 1 again ("Try again" / "Re-understand"), optionally with the stronger model; for a
    /// reply whose automatic render never ran, the render follows. Resets `resumeCount`.
    public func reunderstand(_ messageId: String, smart: Bool = false) async throws {
        guard let row = try database.messages.row(messageId) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        if await runner.isBusy(messageId) || isLeasedElsewhere(row) {
            throw PipelineError(.conflict, PipelineMessages.stillProcessing)
        }
        if let audioId = row.audioMediaId, try media.resolve(audioId) == nil {
            throw PipelineError(.gone, PipelineMessages.sourceAudioPurged)
        }
        if row.audioMediaId == nil, (row.inputText ?? "").isEmpty, !pendingInputExists(row) {
            throw PipelineError(.gone, PipelineMessages.originalGone)
        }
        state.withLock { $0.smart[messageId] = smart ? true : nil }
        _ = try database.messages.update(messageId) {
            $0.status = .queued
            $0.error = nil
            $0.resumeCount = 0
        }
        await runner.enqueue(messageId)
    }

    /// Applies the user's edit to the intent (server PATCH /intent). Returns the updated message.
    @discardableResult
    public func patchIntent(_ messageId: String, _ patch: IntentPatch) throws -> Message {
        let patchIssues = IntentPatch.issues(in: try JSONValue(encoding: patch))
        if !patchIssues.isEmpty {
            throw PipelineError(
                .invalid,
                patchIssues.map { "\($0.path.isEmpty ? "body" : $0.path.joined(separator: ".")): \($0.message)" }
                    .joined(separator: "; "))
        }
        guard let message = try database.messages.get(messageId) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        guard let intent = message.intent else { throw PipelineError(.conflict, PipelineMessages.intentNotReady) }
        let merged = intent.applying(patch)
        let issues = Intent.issues(in: try JSONValue(encoding: merged))
        if !issues.isEmpty { throw PipelineError(.invalid, issues.map(\.message).joined(separator: "; ")) }
        _ = try database.messages.update(messageId) {
            $0.intent = merged
            $0.intentEdited = true
        }
        return try database.messages.get(messageId) ?? message
    }

    /// Asks for a render (server POST /renders): stored as the pending render, then run by the job.
    /// Observe the message for the result; a failure lands in `message.error`.
    public func requestRender(_ messageId: String, _ request: RenderRequest) async throws {
        guard let row = try database.messages.row(messageId) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        guard row.intent != nil else { throw PipelineError(.conflict, PipelineMessages.intentNotReady) }
        if await runner.isBusy(messageId) || isLeasedElsewhere(row) {
            throw PipelineError(.conflict, PipelineMessages.stillProcessing)
        }
        do { _ = try Languages.require(request.targetLang) } catch { throw PipelineError(.invalid, error.message) }
        let pending = PendingRender(request, auto: false)
        _ = try database.messages.update(messageId) {
            $0.pendingRenderJSON = pending.json
            if $0.status == .ready { $0.error = nil }
            $0.resumeCount = 0
        }
        await runner.enqueue(messageId)
    }

    /// Cancels the message's job, waits for it, then removes its media files, its pending input and
    /// its rows (server DELETE /api/messages/:id).
    public func deleteMessage(_ messageId: String) async throws {
        guard try database.messages.row(messageId) != nil else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        await runner.cancel(messageId)
        let pendingInput = try database.messages.row(messageId)?.pendingInputPath
        try media.deleteForMessage(messageId)
        try database.messages.delete(messageId)
        if let pendingInput { try? FileManager.default.removeItem(at: paths.url(forRelativePath: pendingInput)) }
        state.withLock { $0.smart[messageId] = nil }
    }

    /// A short audition clip for a voice in a language, generated once and cached in
    /// `paths.voiceSamples` (concurrent requests share one generation). Returns the .m4a file.
    ///
    /// - Parameters:
    ///   - voice: a Gemini voice name (`Voices.all`) or, for ElevenLabs, a voice id from the account.
    ///   - provider: who voices the sample. The cache key includes provider, voice and language.
    public func voiceSample(voice: String, lang langCode: String, provider: VoiceProvider = .gemini) async throws -> URL {
        switch provider {
        case .gemini:
            guard Voices.isKnown(voice) else { throw PipelineError(.notFound, PipelineMessages.unknownVoice) }
        case .elevenLabs:
            guard VoicePreferences.isValidElevenLabsVoiceId(voice) else {
                throw PipelineError(.notFound, PipelineMessages.unknownVoice)
            }
        }
        let lang: any LanguageProfile
        do { lang = try Languages.require(langCode) } catch { throw PipelineError(.invalid, error.message) }
        let key = Self.voiceSampleKey(provider: provider, voice: voice, lang: lang.code)
        let file = paths.voiceSamples.appending(path: "\(key).m4a", directoryHint: .notDirectory)
        if Self.isNonEmptyFile(file) { return file }
        let speech = self.speech
        let paths = self.paths
        let task: Task<URL, any Error> = state.withLock { s in
            if let running = s.voiceSamples[key] { return running }
            let t = Task<URL, any Error> {
                defer { self.state.withLock { _ = $0.voiceSamples.removeValue(forKey: key) } }
                let request = SpeechRequest(
                    text: lang.voiceSampleText, style: "natural, relaxed, conversational", voice: voice, lang: lang.code)
                let wav: Data
                if let routing = speech as? RoutingSpeech {
                    wav = try await routing.synthesize(request, route: SpeechRoute(provider: provider, voice: voice, label: nil))
                } else {
                    wav = try await speech.synthesize(request)
                }
                let partial = paths.newTmpURL(ext: "m4a")
                defer { try? FileManager.default.removeItem(at: partial) }
                try FileManager.default.createDirectory(at: paths.tmp, withIntermediateDirectories: true)
                _ = try await SpeechAudioEncoder.encode(wavData: wav, to: partial)
                try Self.replaceFile(at: file, with: partial)
                return file
            }
            s.voiceSamples[key] = t
            return t
        }
        return try await task.value
    }

    /// The cache file name (without extension) for a voice sample. Gemini keeps its original
    /// "<voice>-<lang>" names so existing samples stay valid.
    static func voiceSampleKey(provider: VoiceProvider, voice: String, lang: String) -> String {
        switch provider {
        case .gemini: "\(voice)-\(lang)"
        case .elevenLabs: "elevenlabs-\(voice)-\(lang)"
        }
    }

    /// The render's audio card: the stored file, or rebuilt from the render audio when the card is
    /// missing (cards are not backed up). Nil when the render has no audio (or it was purged).
    public func rebuildCardIfMissing(_ render: Render) async throws -> MediaStore.Resolved? {
        switch try media.cardState(for: render) {
        case .none:
            return nil
        case .present(let card):
            return card
        case .missing(let audio, let target):
            let media = self.media
            let paths = self.paths
            let task: Task<MediaStore.Resolved?, any Error> = state.withLock { s in
                if let running = s.cards[target.id] { return running }
                let t = Task<MediaStore.Resolved?, any Error> {
                    defer { self.state.withLock { _ = $0.cards.removeValue(forKey: target.id) } }
                    let scratch = paths.newTmpURL(ext: "mp4")
                    defer { try? FileManager.default.removeItem(at: scratch) }
                    try FileManager.default.createDirectory(at: paths.tmp, withIntermediateDirectories: true)
                    _ = try await AudioCardRenderer.render(audio: audio.url, to: scratch)
                    try Self.replaceFile(at: target.url, with: scratch)
                    try media.register(target, messageId: render.messageId)
                    return try media.resolve(target.id)
                }
                s.cards[target.id] = t
                return t
            }
            return try await task.value
        }
    }

    /// Retention (PLAN.md): media older than `retentionDays` is purged (text stays) and Inbox/Tmp
    /// entries older than 6 hours are removed. Runs at most hourly unless `force` (use force when
    /// the setting changes). Returns the number of media files purged, or nil when skipped.
    @discardableResult
    public func runRetentionSweep(force: Bool = false) async throws -> Int? {
        let now = clock()
        let due = state.withLock { s -> Bool in
            if !force, let last = s.lastSweep, now.timeIntervalSince(last) < options.retentionInterval { return false }
            s.lastSweep = now
            return true
        }
        guard due else { return nil }
        let days = try database.settings.get().retentionDays
        return try media.sweep(retentionDays: days, now: now)
    }

    /// Call on app launch and activation: re-enqueues unfinished messages whose lease expired while
    /// their `resumeCount` is under `options.maxResumes` (incrementing it), and fails the others with
    /// "Interrupted before it finished. Tap Try again." Leases held under this process's owner id by
    /// no running job (left over from a killed previous run) are released first.
    @discardableResult
    public func recover() async throws -> RecoveryReport {
        var report = RecoveryReport()
        let busy = await runner.busyMessageIds
        for row in try database.messages.unfinished() where row.leaseOwner == owner && !busy.contains(row.id) {
            try database.messages.release(row.id, owner: owner)
        }
        for row in try database.messages.recoverable(now: clock()) where !busy.contains(row.id) {
            if row.pendingInputPath != nil, !pendingInputExists(row), row.audioMediaId == nil,
                JSString.trim(row.inputText ?? "").isEmpty
            {
                _ = try database.messages.update(row.id) {
                    $0.status = .failed
                    $0.error = PipelineMessages.originalGone
                    $0.pendingInputPath = nil
                }
                report.failed.append(row.id)
            } else if row.resumeCount < options.maxResumes {
                try database.messages.incrementResumeCount(row.id)
                if await runner.enqueue(row.id, userInitiated: false) { report.resumed.append(row.id) }
            } else {
                _ = try database.messages.update(row.id) {
                    $0.status = .failed
                    $0.error = PipelineMessages.interrupted
                }
                report.failed.append(row.id)
            }
        }
        return report
    }

    // MARK: - Job

    /// One job: the stages that still have work. Throws only when cancelled.
    func process(_ messageId: String, _ context: JobContext) async throws -> JobOutcome {
        do {
            try await runStages(messageId, context)
            return .finished
        } catch let failure as RecordedFailure {
            return .failed(failure.message)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            let message = userMessage(error)
            if options.deferWhenOffline, GeminiErrorKind(error) == .offline { return .deferred(message) }
            _ = try? database.messages.update(messageId) {
                $0.status = .failed
                $0.error = message
            }
            state.withLock { $0.smart[messageId] = nil }
            return .failed(message)
        }
    }

    private func runStages(_ id: String, _ context: JobContext) async throws {
        guard var row = try database.messages.row(id) else { return }
        let inFlight = MessageRepository.inFlightStatuses
        if inFlight.contains(row.status), row.pendingInputPath != nil {
            try Task.checkCancellation()
            context.stage(.extractingAudio)
            try await ingest(row)
            guard let next = try database.messages.row(id) else { return }
            row = next
        }
        if inFlight.contains(row.status) {
            try Task.checkCancellation()
            context.stage(.understanding)
            try await understand(row)
            guard let next = try database.messages.row(id) else { return }
            row = next
        }
        if row.pendingRenderJSON != nil, row.intent != nil {
            try Task.checkCancellation()
            try await renderPending(row, context)
        }
    }

    /// Stage 0: the original in Inbox -> stored source audio; the original is deleted.
    private func ingest(_ row: MessageRow) async throws {
        guard let rel = row.pendingInputPath else { return }
        let id = row.id
        let input = paths.url(forRelativePath: rel)
        let fm = FileManager.default
        guard fm.fileExists(atPath: input.path(percentEncoded: false)) else {
            _ = try database.messages.update(id) { $0.pendingInputPath = nil }
            if row.audioMediaId == nil, JSString.trim(row.inputText ?? "").isEmpty {
                throw PipelineError(.gone, PipelineMessages.originalGone)
            }
            return
        }
        _ = try database.messages.update(id) { $0.status = .extractingAudio }

        try fm.createDirectory(at: paths.tmp, withIntermediateDirectories: true)
        let scratch = paths.newTmpURL(ext: "m4a")
        let prepared: PreparedAudio
        do {
            prepared = try await MediaIngest.prepare(input: input, output: scratch)
        } catch {
            try? fm.removeItem(at: scratch)
            if isCancellation(error) { throw CancellationError() }
            // Like the server, the original goes even when extraction fails.
            try? fm.removeItem(at: input)
            _ = try? database.messages.update(id) { $0.pendingInputPath = nil }
            throw error
        }

        let allocation: MediaStore.Allocation
        var silent = false
        switch prepared {
        case .extracted(let extraction):
            allocation = media.allocate(.sourceAudio, ext: "m4a")
            try Self.replaceFile(at: allocation.url, with: scratch)
            silent = extraction.isSilent
        case .passthrough:
            // AVFoundation cannot decode it (Ogg on iOS): keep the original bytes; no silence check.
            allocation = media.allocate(.sourceAudio, ext: Self.passthroughExtension(input))
            try Self.replaceFile(at: allocation.url, with: input)
        }
        try media.register(allocation, messageId: id)
        _ = try database.messages.update(id) {
            $0.audioMediaId = allocation.id
            $0.pendingInputPath = nil
            if silent {
                $0.status = .failed
                $0.error = MediaMessages.silent
            }
        }
        try? fm.removeItem(at: input)
        try? fm.removeItem(at: scratch)
        if silent { throw RecordedFailure(MediaMessages.silent) }
        try MediaLimits.checkRequestSize(audioFile: allocation.url)
    }

    /// Stage 1 (server `understand`).
    private func understand(_ row: MessageRow) async throws {
        let id = row.id
        _ = try database.messages.update(id) {
            $0.status = .understanding
            $0.error = nil
        }
        let settings = try database.settings.get()
        let contact = try row.contactId.flatMap { try database.contacts.get($0) }
        let source = try Languages.require(row.sourceLang)
        let target = try Languages.require(row.targetLang)
        let owner = try Languages.require(settings.ownerLang)

        var audio: AudioInput?
        if let mediaId = row.audioMediaId {
            guard let file = try media.resolve(mediaId) else {
                throw PipelineError(.gone, PipelineMessages.sourceAudioPurged)
            }
            try MediaLimits.checkRequestSize(audioFile: file.url)
            audio = AudioInput(fileURL: file.url, mimeType: Self.audioMime(file))
        }
        if audio == nil, JSString.trim(row.inputText ?? "").isEmpty {
            throw PipelineError(.invalid, PipelineMessages.nothingToUnderstand)
        }

        let history = try contact.map {
            try database.messages.recentWithContact($0.id, excluding: id, limit: options.historySize)
        } ?? []
        let prompt = Prompts.understand(
            direction: row.direction, settings: settings, source: source, owner: owner, target: target,
            contact: contact, history: history, text: row.inputText, hasAudio: audio != nil)
        let smart = state.withLock { $0.smart[id] ?? false }
        var intent = try await generateValidated(
            Intent.self,
            StructuredRequest(
                system: prompt.system, prompt: prompt.prompt, audio: audio, schemaJSON: ModelSchema.intent.compactJSON,
                smart: smart, label: "understand"))
        if source.code == owner.code { intent.tokens = [] }
        try Task.checkCancellation()
        _ = try database.messages.update(id) {
            $0.intent = intent
            $0.intentEdited = false
            $0.status = .ready
            $0.error = nil
        }
        state.withLock { $0.smart[id] = nil }
    }

    /// The pending render: the automatic one (server `autoRender`) or a manual one.
    private func renderPending(_ row: MessageRow, _ context: JobContext) async throws {
        let id = row.id
        guard let pending = PendingRender.of(row) else {
            try database.messages.setPendingRender(id, nil)
            return
        }
        if pending.isAuto {
            let confirmFirst = try database.settings.get().confirmIntentFirst
            if row.direction != .reply || confirmFirst {
                try database.messages.setPendingRender(id, nil)
                return
            }
        }
        context.stage(.rendering)
        do {
            _ = try await render(messageId: id, request: pending.request)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            if options.deferWhenOffline, GeminiErrorKind(error) == .offline { throw error }
            let message = userMessage(error)
            _ = try? database.messages.update(id) {
                $0.pendingRenderJSON = nil
                $0.error = pending.isAuto ? PipelineMessages.automaticRenderFailed(message) : message
            }
        }
    }

    /// Stages 2 and 3 (server `render`): draft, then back-translation + drift check in parallel with
    /// speech. The render row is inserted and the pending request cleared in one transaction.
    func render(messageId id: String, request req: RenderRequest) async throws -> Render {
        guard let message = try database.messages.get(id) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        guard let intent = message.intent else { throw PipelineError(.conflict, PipelineMessages.intentNotReady) }
        let settings = try database.settings.get()
        let contact = try message.contactId.flatMap { try database.contacts.get($0) }
        let target = try Languages.require(req.targetLang)
        let owner = try Languages.require(settings.ownerLang)
        let register = Defaults.register(
            requested: req.register, contactDefault: contact?.defaultRegister, settings: settings)
        let wantAudio = Defaults.wantAudio(
            requested: req.wantAudio, contactDefault: contact?.defaultWantAudio, settings: settings)
        let toneAuto = req.tone == .auto
        let tone = req.tone.resolved(suggested: intent.suggestedTone)
        // Replies speak as the owner; re-rendering someone else's message keeps their voice.
        let speakerGender = message.direction == .reply ? settings.ownerGender : intent.speakerGender
        let history = try contact.map {
            try database.messages.recentWithContact($0.id, excluding: id, limit: options.historySize)
        } ?? []

        let prompt = Prompts.render(
            intent: intent, settings: settings, owner: owner, target: target, contact: contact, history: history,
            tone: tone, register: register, speakerGender: speakerGender)
        let draft = try await generateValidated(
            RenderDraft.self,
            StructuredRequest(
                system: prompt.system, prompt: prompt.prompt, schemaJSON: ModelSchema.render.compactJSON,
                smart: req.smart, label: "render"))
        let spoken = Languages.prepareSpeechText(
            draft.textForSpeech.isEmpty ? draft.text : draft.textForSpeech, for: target)
        let textForSpeech = spoken.isEmpty ? draft.text : spoken
        let recipientName = message.direction == .reply ? contact?.name : nil

        async let check = backTranslateAndCheck(
            intent: intent, text: draft.text, tone: tone, register: register, owner: owner, target: target,
            recipientName: recipientName)
        let route = (speech as? RoutingSpeech)?.route(geminiVoice: settings.voice)
        async let audio = speakIfWanted(
            wantAudio, messageId: id,
            SpeechRequest(
                text: textForSpeech, style: Tones.ttsStyle(for: tone, register: register), voice: settings.voice,
                lang: target.code, tone: tone, register: register),
            route: route)
        let (checked, voice) = try await (check, audio)
        try Task.checkCancellation()

        let romanization = JSString.trim(draft.romanization)
        let render = Render(
            id: newStoreId(), messageId: id, targetLang: target.code, tone: tone, toneAuto: toneAuto ? true : nil,
            register: register, text: JSString.trim(draft.text), textForSpeech: textForSpeech,
            romanization: target.needsRomanization && !romanization.isEmpty ? romanization : nil,
            backTranslation: checked.backTranslation, driftNotes: checked.driftNotes, choices: draft.choices,
            alternates: draft.alternates, audioMediaId: voice.audioMediaId, videoCardMediaId: voice.cardMediaId,
            audioError: voice.error, audioVoice: voice.audioMediaId != nil ? voice.voiceLabel : nil,
            createdAt: Timestamp.string(from: clock()))
        guard try database.messages.row(id) != nil else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        try database.messages.completeRender(render)
        return render
    }

    /// Back-translation (sees only the rendered text) then the drift check. Never fails the render;
    /// throws only when cancelled.
    private func backTranslateAndCheck(
        intent: Intent, text: String, tone: ToneID, register: Register, owner: any LanguageProfile,
        target: any LanguageProfile, recipientName: String?
    ) async throws -> (backTranslation: String, driftNotes: [String]) {
        if owner.code == target.code { return (text, []) }
        let backTranslation: String
        do {
            // This call sees ONLY the rendered text: no intent, no original.
            let p = Prompts.backTranslation(text: text, from: target, to: owner, recipientName: recipientName)
            backTranslation = try await generateValidated(
                BackTranslation.self,
                StructuredRequest(
                    system: p.system, prompt: p.prompt, schemaJSON: ModelSchema.backTranslation.compactJSON,
                    effort: .low, label: "back-translation")
            ).backTranslation
        } catch {
            if isCancellation(error) { throw CancellationError() }
            return ("", [PipelineMessages.backTranslationUnavailable(userMessage(error))])
        }
        do {
            let p = Prompts.drift(
                intent: intent, text: text, backTranslation: backTranslation, tone: tone, register: register,
                owner: owner, target: target)
            let drift = try await generateValidated(
                DriftCheck.self,
                StructuredRequest(
                    system: p.system, prompt: p.prompt, schemaJSON: ModelSchema.drift.compactJSON, effort: .low,
                    label: "drift-check"))
            return (backTranslation, drift.driftNotes)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            return (backTranslation, [PipelineMessages.driftCheckUnavailable(userMessage(error))])
        }
    }

    struct SpeechResult: Sendable {
        var audioMediaId: String?
        var cardMediaId: String?
        var error: String?
        var voiceLabel: String?
    }

    private func speakIfWanted(
        _ want: Bool, messageId: String, _ request: SpeechRequest, route: SpeechRoute?
    ) async throws -> SpeechResult {
        guard want else { return SpeechResult() }
        var result = try await speak(messageId: messageId, request, route: route)
        result.voiceLabel = route?.label
        return result
    }

    /// TTS -> .m4a + MP4 audio card. Failures become `audioError`; throws only when cancelled.
    private func speak(messageId: String, _ request: SpeechRequest, route: SpeechRoute?) async throws -> SpeechResult {
        if request.text.utf16.count > options.maxSpeechCharacters {
            return SpeechResult(error: PipelineMessages.ttsTooLong)
        }
        do {
            let wav: Data
            if let routing = speech as? RoutingSpeech, let route {
                wav = try await routing.synthesize(request, route: route)
            } else {
                wav = try await speech.synthesize(request)
            }
            try Task.checkCancellation()
            let m4a = media.allocate(.renderAudio, ext: "m4a")
            try FileManager.default.createDirectory(
                at: m4a.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try await SpeechAudioEncoder.encode(wavData: wav, to: m4a.url)
            try media.register(m4a, messageId: messageId)
            let card = media.allocate(.renderCard, ext: "mp4")
            do {
                try FileManager.default.createDirectory(
                    at: card.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try await AudioCardRenderer.render(audio: m4a.url, to: card.url)
                try media.register(card, messageId: messageId)
                return SpeechResult(audioMediaId: m4a.id, cardMediaId: card.id)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                try? FileManager.default.removeItem(at: card.url)
                return SpeechResult(audioMediaId: m4a.id, error: PipelineMessages.cardFailed(userMessage(error)))
            }
        } catch {
            if isCancellation(error) { throw CancellationError() }
            // A missing ElevenLabs key or voice is a setup step, not a failed generation: say only that.
            switch ElevenLabsErrorKind(error) {
            case .missingKey, .missingVoice: return SpeechResult(error: userMessage(error))
            default: return SpeechResult(error: PipelineMessages.speechFailed(userMessage(error)))
            }
        }
    }

    // MARK: - Structured generation

    /// One structured call, validated; on invalid output (or "invalid JSON" / "no text" from the
    /// provider) a single retry with the problem appended to the prompt (server `generateValidated`).
    public func generateValidated<T: ModelOutput>(_ type: T.Type, _ request: StructuredRequest) async throws -> T {
        var lastProblem = ""
        for attempt in 0..<2 {
            var r = request
            if attempt > 0 { r.prompt = request.prompt + PipelineMessages.retrySuffix(lastProblem) }
            let raw: Data
            do {
                raw = try await reasoning.generateJSON(r)
            } catch let error as ProviderError
                where attempt == 0 && (error.message.contains("invalid JSON") || error.message.contains("no text"))
            {
                lastProblem = error.message
                continue
            }
            do {
                return try T.validated(from: raw)
            } catch {
                lastProblem = error.summary
            }
        }
        throw ProviderError(PipelineMessages.invalidTwice(label: request.label, problem: lastProblem))
    }

    // MARK: - Helpers

    func jobTitle(_ id: String) -> String {
        guard let row = try? database.messages.row(id) else { return "Translating a message" }
        return row.direction == .reply ? "Writing your reply" : "Understanding a message"
    }

    private func isLeasedElsewhere(_ row: MessageRow) -> Bool {
        row.isLeased(at: clock()) && row.leaseOwner != owner
    }

    private func pendingInputExists(_ row: MessageRow) -> Bool {
        guard let rel = row.pendingInputPath else { return false }
        return FileManager.default.fileExists(atPath: paths.url(forRelativePath: rel).path(percentEncoded: false))
    }

    /// `file` if it is already in Inbox, else a copy of it in Inbox.
    private func adoptIntoInbox(_ file: URL) throws -> URL {
        if let rel = paths.relativePath(of: file), rel.hasPrefix("Inbox/") { return file }
        try FileManager.default.createDirectory(at: paths.inbox, withIntermediateDirectories: true)
        let ext = file.pathExtension.lowercased()
        let copy = paths.newInboxURL(ext: ext)
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    /// Mime type to send for a stored source file. Rows store "application/octet-stream" for
    /// extensions `MediaStore` does not know (the passthrough Ogg).
    static func audioMime(_ file: MediaStore.Resolved) -> String {
        if file.mime.hasPrefix("audio/") { return file.mime }
        switch file.url.pathExtension.lowercased() {
        case "ogg", "oga", "opus": return "audio/ogg"
        case "wav": return "audio/wav"
        default: return "audio/mp4"
        }
    }

    static func passthroughExtension(_ input: URL) -> String {
        let ext = input.pathExtension.lowercased()
        return ["ogg", "oga", "opus"].contains(ext) ? ext : "ogg"
    }

    static func isNonEmptyFile(_ url: URL) -> Bool {
        ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }

    /// Moves `source` to `destination`, replacing it and creating the folder.
    static func replaceFile(at destination: URL, with source: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path(percentEncoded: false)) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: source, to: destination)
    }
}

/// The message was already marked failed (atomically with the stage's result).
struct RecordedFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Lets the runner's work closure reach the pipeline without a retain cycle.
final class WeakBox<T: AnyObject & Sendable>: Sendable {
    private struct Ref { weak var value: T? }
    private let ref = Mutex(Ref())

    var value: T? {
        get { ref.withLock { $0.value } }
        set { ref.withLock { $0.value = newValue } }
    }
}
