import Foundation
import Synchronization
import TranslateCore
import TranslateMedia
import TranslateServerClient
import TranslateStages
import TranslateStore

/// Tunables.
public struct PipelineOptions: Sendable, Equatable {
    /// Leave a message resumable instead of failing it when the network is offline (the share
    /// extension: "The message is saved; it will finish when you open Nuan").
    public var deferWhenOffline: Bool
    /// Messages of prompt history.
    public var historySize: Int
    /// Rough guard for the TTS input limit, in UTF-16 units (for `LocalNuanService`; the server
    /// applies its own).
    public var maxSpeechCharacters: Int
    public var maxConcurrentJobs: Int
    public var lease: LeaseTiming
    /// `recover()` re-enqueues a message while its `resumeCount` is below this.
    public var maxResumes: Int
    /// `runRetentionSweep()` runs at most this often unless forced.
    public var retentionInterval: TimeInterval
    /// Seconds each long poll of a server job may wait.
    public var pollWait: Int
    /// How many times one stage submits its job again (with a new id) when the server reports it
    /// lost or expired, or forgot it.
    public var maxJobResubmits: Int
    /// Voice samples older than this are downloaded again.
    public var sampleCacheLifetime: TimeInterval

    public init(
        deferWhenOffline: Bool = false,
        historySize: Int = 6,
        maxSpeechCharacters: Int = 4000,
        maxConcurrentJobs: Int = 3,
        lease: LeaseTiming = .standard,
        maxResumes: Int = 2,
        retentionInterval: TimeInterval = 3600,
        pollWait: Int = ServerClient.defaultPollWait,
        maxJobResubmits: Int = 2,
        sampleCacheLifetime: TimeInterval = 86_400
    ) {
        self.deferWhenOffline = deferWhenOffline
        self.historySize = historySize
        self.maxSpeechCharacters = maxSpeechCharacters
        self.maxConcurrentJobs = maxConcurrentJobs
        self.lease = lease
        self.maxResumes = maxResumes
        self.retentionInterval = retentionInterval
        self.pollWait = pollWait
        self.maxJobResubmits = maxJobResubmits
        self.sampleCacheLifetime = sampleCacheLifetime
    }
}

/// What `recover()` did.
public struct RecoveryReport: Sendable, Equatable {
    /// Re-enqueued (their `resumeCount` was incremented).
    public var resumed: [String] = []
    /// Re-enqueued to attach to their server job again (not counted against `maxResumes`).
    public var reattached: [String] = []
    /// Marked failed ("Interrupted before it finished. Tap Try again." or the original is gone).
    public var failed: [String] = []

    public init(resumed: [String] = [], reattached: [String] = [], failed: [String] = []) {
        self.resumed = resumed
        self.reattached = reattached
        self.failed = failed
    }
}

/// The message pipeline plus the user actions the UI calls.
///
/// One job per message runs, in order: ingest when `pendingInputPath` is set (on the phone), understand
/// while the status is still in flight, render when `pendingRenderJSON` is set. Understand and render
/// run as jobs on Nuan's server (`NuanService`): the job id is stored on the message before the job
/// is sent, so running a message again attaches to the same server job instead of creating
/// another, and each stage's result is stored (and the job id cleared) before the next starts. A
/// render row is inserted together with clearing the request (`completeRender`), so renders never
/// duplicate.
public final class Pipeline: Sendable {
    public let database: AppDatabase
    public let media: MediaStore
    public let paths: AppPaths
    /// Nuan's server (or its in-process stand-in).
    public let service: any NuanService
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
        service: any NuanService,
        owner: String = "app",
        clock: @escaping @Sendable () -> Date = { Date() },
        options: PipelineOptions = PipelineOptions(),
        background: any BackgroundActivity = NoBackgroundActivity()
    ) {
        let box = WeakBox<Pipeline>()
        self.database = database
        self.paths = paths
        self.media = media ?? MediaStore(paths: paths, db: database)
        self.service = service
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

    /// Creates a message and starts its job.
    ///
    /// - Parameters:
    ///   - input: direction, optional languages (see `Defaults.langs`), person, text and, for
    ///     replies, tone / formality / audio (resolved at render time).
    ///   - file: audio or video to translate. A file inside `paths.inbox` is taken over (and deleted
    ///     when creation fails); a file elsewhere is copied into Inbox first.
    /// - Throws: `PipelineError` (`.invalid`) or `MediaError` with user-facing wording, before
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
    /// reply whose automatic render never ran, the render follows. Resets `resumeCount`. A server
    /// job that is still attached (the connection dropped while it ran) is picked up again rather
    /// than sent twice, unless the stronger model is asked for.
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
            if smart { $0.understandJobId = nil }
        }
        await runner.enqueue(messageId)
    }

    /// "Try again" after the server could not be reached: a failed message is understood again
    /// (`reunderstand`); one left unfinished (the share extension leaves it for later, the app keeps
    /// a render it could not send) runs what is left. Either way the jobs stored on the message are
    /// attached to again, so nothing is sent twice. Resets `resumeCount`.
    public func retry(_ messageId: String) async throws {
        guard let row = try database.messages.row(messageId) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        if row.status == .failed {
            try await reunderstand(messageId)
            return
        }
        if await runner.isBusy(messageId) || isLeasedElsewhere(row) {
            throw PipelineError(.conflict, PipelineMessages.stillProcessing)
        }
        guard MessageRepository.inFlightStatuses.contains(row.status) || row.pendingRenderJSON != nil else { return }
        _ = try database.messages.update(messageId) {
            if $0.status == .ready { $0.error = nil }
            $0.resumeCount = 0
        }
        await runner.enqueue(messageId)
    }

    /// Applies the user's edit to the intent. Returns the updated message.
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

    /// Asks for a render: stored as the pending render, then run by the job.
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
            $0.renderJobId = nil
            if $0.status == .ready { $0.error = nil }
            $0.resumeCount = 0
        }
        await runner.enqueue(messageId)
    }

    /// Cancels the message's job, waits for it, then removes its media files, its pending input and
    /// its rows.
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

    /// A voice's sample in a language, downloaded from the server once and cached in
    /// `paths.voiceSamples` (concurrent requests share one download; a cached copy older than
    /// `options.sampleCacheLifetime` is refreshed, and kept when the refresh fails). Samples are made
    /// ahead of time on the server: playing one never generates speech. Returns the WAV file.
    public func voiceSample(_ voice: ServerVoice, lang langCode: String) async throws -> URL {
        let lang: any LanguageProfile
        do { lang = try Languages.require(langCode) } catch { throw PipelineError(.invalid, error.message) }
        guard let path = voice.samples[lang.code] else { throw PipelineError(.notFound, ServerMessages.sampleMissing) }
        let key = Self.voiceSampleKey(voice: voice.choice, lang: lang.code)
        let file = paths.voiceSamples.appending(path: "\(key).wav", directoryHint: .notDirectory)
        if let age = Self.fileAge(file, now: clock()), age < options.sampleCacheLifetime { return file }
        let service = self.service
        let paths = self.paths
        let task: Task<URL, any Error> = state.withLock { s in
            if let running = s.voiceSamples[key] { return running }
            let t = Task<URL, any Error> {
                defer { self.state.withLock { _ = $0.voiceSamples.removeValue(forKey: key) } }
                let wav: Data
                do {
                    wav = try await service.sample(path: path)
                } catch {
                    if !isCancellation(error), Self.isNonEmptyFile(file) { return file }
                    throw error
                }
                guard wav.count > 44, wav.starts(with: Data("RIFF".utf8)) else {
                    throw ServerError.badResponse("sample is not WAV")
                }
                try FileManager.default.createDirectory(at: paths.tmp, withIntermediateDirectories: true)
                let partial = paths.newTmpURL(ext: "wav")
                defer { try? FileManager.default.removeItem(at: partial) }
                try wav.write(to: partial)
                try Self.replaceFile(at: file, with: partial)
                return file
            }
            s.voiceSamples[key] = t
            return t
        }
        return try await task.value
    }

    /// The cache file name (without extension) for a voice sample.
    static func voiceSampleKey(voice: VoiceChoice, lang: String) -> String {
        let safe = voice.voiceId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\(voice.provider.rawValue)-\(safe)-\(lang)"
    }

    /// Seconds since the file was written, nil when it is missing or empty.
    static func fileAge(_ url: URL, now: Date) -> TimeInterval? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
            (values.fileSize ?? 0) > 0, let modified = values.contentModificationDate
        else { return nil }
        return max(0, now.timeIntervalSince(modified))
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

    /// Retention: media older than `retentionDays` is purged (text stays) and Inbox/Tmp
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

    /// Call on app launch and activation. Unfinished messages whose lease expired are picked up:
    /// one with a server job attached (the app or the share extension stopped while the server
    /// worked on it, or could not reach it) is re-enqueued to fetch that job's result, without
    /// counting against `options.maxResumes`; any other is re-enqueued while its `resumeCount` is
    /// under `options.maxResumes` (incrementing it), and failed with "Interrupted before it finished.
    /// Tap Try again." after that. A message that failed only because the server could not be
    /// reached, with its understand job still attached, is run again the same way (it fails again,
    /// quickly, while the server is still away). Leases held under this process's owner id by no
    /// running job (left over from a killed previous run) are released first.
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
            } else if Self.hasAttachedJob(row) {
                if await runner.enqueue(row.id, userInitiated: false) { report.reattached.append(row.id) }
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
        for row in try database.messages.failedWithUnderstandJob(now: clock())
        where !busy.contains(row.id) && row.error == ServerMessages.unreachable {
            _ = try database.messages.update(row.id) {
                $0.status = .queued
                $0.error = nil
            }
            if await runner.enqueue(row.id, userInitiated: false) { report.reattached.append(row.id) }
        }
        return report
    }

    /// The stage the message is at has a server job: understand while in flight, else the render.
    static func hasAttachedJob(_ row: MessageRow) -> Bool {
        if MessageRepository.inFlightStatuses.contains(row.status) { return row.understandJobId != nil }
        return row.pendingRenderJSON != nil && row.renderJobId != nil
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
            if options.deferWhenOffline, isUnreachable(error) { return .deferred(message) }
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
            // The original goes even when extraction fails.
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

    /// Stage 1: understand the message, as a server job.
    private func understand(_ row: MessageRow) async throws {
        let id = row.id
        _ = try database.messages.update(id) {
            $0.status = .understanding
            $0.error = nil
        }
        let settings = try database.settings.get()
        let contact = try row.contactId.flatMap { try database.contacts.get($0) }
        _ = try Languages.require(row.sourceLang)
        _ = try Languages.require(row.targetLang)
        _ = try Languages.require(settings.ownerLang)

        var audioFile: MediaStore.Resolved?
        if let mediaId = row.audioMediaId {
            guard let file = try media.resolve(mediaId) else {
                throw PipelineError(.gone, PipelineMessages.sourceAudioPurged)
            }
            try MediaLimits.checkRequestSize(audioFile: file.url)
            audioFile = file
        }
        let text = JSString.trim(row.inputText ?? "")
        if audioFile == nil, text.isEmpty {
            throw PipelineError(.invalid, PipelineMessages.nothingToUnderstand)
        }
        let history = try contact.map {
            try database.messages.recentWithContact($0.id, excluding: id, limit: options.historySize)
        } ?? []
        let smart = state.withLock { $0.smart[id] ?? false }
        let service = self.service
        let (result, jobId) = try await runJob(id, \.understandJobId) { jobId in
            // Read only when the job is actually sent (not when attaching to an existing one).
            let audio = try audioFile.map {
                AudioUpload(mimeType: Self.audioMime($0), data: try Data(contentsOf: $0.url, options: .mappedIfSafe))
            }
            let input = UnderstandJobInput(
                direction: row.direction, owner: OwnerProfile(lang: settings.ownerLang, gender: settings.ownerGender),
                sourceLang: row.sourceLang, targetLang: row.targetLang, text: text.isEmpty ? nil : text, audio: audio,
                contact: contact.map(ContactProfile.init), history: history.isEmpty ? nil : history.map(HistoryEntry.init),
                smart: smart ? true : nil)
            return try await service.createJob(JobRequest(id: jobId, understand: input))
        }
        guard result.kind == "understand", let received = result.intent,
            let intent = try? Intent.validated(from: JSONEncoder().encode(received))
        else {
            await finishJob(id, \.understandJobId, jobId)
            throw ServerError.badResponse("understand result")
        }
        try Task.checkCancellation()
        _ = try database.messages.update(id) {
            $0.intent = intent
            $0.intentEdited = false
            $0.status = .ready
            $0.error = nil
            $0.understandJobId = nil
        }
        state.withLock { $0.smart[id] = nil }
        await acknowledge(jobId)
    }

    /// The pending render: the automatic one or a manual one.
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
        // An error on a ready message is the last render's; this one starts afresh.
        if row.status == .ready, row.error != nil { _ = try database.messages.update(id) { $0.error = nil } }
        context.stage(.rendering)
        do {
            _ = try await render(messageId: id, request: pending.request)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            let message = userMessage(error)
            if isUnreachable(error) {
                if options.deferWhenOffline { throw error }
                // Keep the request and its job: Try again (`retry`) or the next `recover()` attaches
                // to the same job instead of sending another.
                _ = try? database.messages.update(id) {
                    $0.error = pending.isAuto ? PipelineMessages.automaticRenderFailed(message) : message
                }
                return
            }
            _ = try? database.messages.update(id) {
                $0.pendingRenderJSON = nil
                $0.renderJobId = nil
                $0.error = pending.isAuto ? PipelineMessages.automaticRenderFailed(message) : message
            }
        }
    }

    /// Stages 2 and 3 as a server job: the draft, back-translation, drift check and speech. The
    /// speech comes back as WAV and is encoded to .m4a with a video card here. The render row is
    /// inserted and the pending request cleared in one transaction.
    func render(messageId id: String, request req: RenderRequest) async throws -> Render {
        guard let message = try database.messages.get(id) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        guard let intent = message.intent else { throw PipelineError(.conflict, PipelineMessages.intentNotReady) }
        let settings = try database.settings.get()
        let contact = try message.contactId.flatMap { try database.contacts.get($0) }
        let target = try Languages.require(req.targetLang)
        _ = try Languages.require(settings.ownerLang)
        let register = Defaults.register(
            requested: req.register, contactDefault: contact?.defaultRegister, settings: settings)
        let wantAudio = Defaults.wantAudio(
            requested: req.wantAudio, contactDefault: contact?.defaultWantAudio, settings: settings)
        let history = try contact.map {
            try database.messages.recentWithContact($0.id, excluding: id, limit: options.historySize)
        } ?? []

        var speechNote: String?
        var voice: VoiceChoice?
        if wantAudio {
            let preferences = (try? database.voicePreferences.get()) ?? .defaults
            voice = Self.voiceChoice(settings: settings, preferences: preferences)
            if voice == nil { speechNote = PipelineMessages.pickVoice }
        }
        let input = RenderJobInput(
            direction: message.direction, owner: OwnerProfile(lang: settings.ownerLang, gender: settings.ownerGender),
            targetLang: target.code, intent: intent, contact: contact.map(ContactProfile.init),
            history: history.isEmpty ? nil : history.map(HistoryEntry.init), tone: req.tone, register: register, speech: voice,
            smart: req.smart ? true : nil)
        let service = self.service
        let refusedVoice = Mutex<String?>(nil)
        let (result, jobId) = try await runJob(id, \.renderJobId) { jobId in
            do {
                return try await service.createJob(JobRequest(id: jobId, render: input))
            } catch let e as ServerError where input.speech != nil && Self.voiceRefusals.contains(e.code) {
                // The voice is not available (any more): write the reply anyway, without audio.
                refusedVoice.withLock { $0 = e.errorDescription }
                var silent = input
                silent.speech = nil
                return try await service.createJob(JobRequest(id: jobId, render: silent))
            }
        }
        guard result.kind == "render", let body = result.render else {
            await finishJob(id, \.renderJobId, jobId)
            throw ServerError.badResponse("render result")
        }
        try Task.checkCancellation()

        var spoken = SpeechResult()
        if let audio = result.audio {
            spoken = try await storeSpeech(audio.data, messageId: id)
        }
        let audioError = spoken.error ?? body.audioError ?? refusedVoice.withLock { $0 } ?? speechNote
        let render = Render(
            id: newStoreId(), messageId: id, targetLang: body.targetLang, tone: body.tone, toneAuto: body.toneAuto ? true : nil,
            register: body.register, text: body.text, textForSpeech: body.textForSpeech, romanization: body.romanization,
            backTranslation: body.backTranslation, driftNotes: body.driftNotes, choices: body.choices,
            alternates: body.alternates, audioMediaId: spoken.audioMediaId, videoCardMediaId: spoken.cardMediaId,
            audioError: spoken.audioMediaId == nil ? audioError : spoken.error,
            audioVoice: spoken.audioMediaId != nil ? body.voice?.label : nil, createdAt: Timestamp.string(from: clock()))
        guard try database.messages.row(id) != nil else {
            await acknowledge(jobId)
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        try database.messages.completeRender(render)
        await acknowledge(jobId)
        return render
    }

    /// Codes for which a render is sent again without speech.
    static let voiceRefusals: Set<String> = ["voice_not_allowed", "speech_unavailable"]

    /// The voice chosen in Settings: the Gemini voice, or the ElevenLabs voice (nil when ElevenLabs
    /// is chosen without a voice).
    public static func voiceChoice(settings: Settings, preferences: VoicePreferences) -> VoiceChoice? {
        switch preferences.provider {
        case .gemini:
            return VoiceChoice(provider: .gemini, voiceId: settings.voice)
        case .elevenLabs:
            return preferences.elevenLabsVoiceId.map { VoiceChoice(provider: .elevenlabs, voiceId: $0) }
        }
    }

    struct SpeechResult: Sendable {
        var audioMediaId: String?
        var cardMediaId: String?
        var error: String?
    }

    /// The server's WAV -> stored .m4a + MP4 audio card. Failures become an audio error; throws
    /// only when cancelled.
    private func storeSpeech(_ wav: Data, messageId: String) async throws -> SpeechResult {
        do {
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
            return SpeechResult(error: PipelineMessages.speechFailed(userMessage(error)))
        }
    }

    // MARK: - Server jobs

    /// Runs one stage's server job to the end and returns its result with the id it finished
    /// under. Attaches to the job stored in `column` when the server knows it; otherwise stores a
    /// new id there first, then sends `submit(id)` (the server ignores a repeat of a known id, so a
    /// retried request never makes a second job). A job the server reports lost, expired or no
    /// longer knows is sent again, with a new id, at most `options.maxJobResubmits` times.
    ///
    /// The id stays on the message when the server cannot be reached (the job may exist). It is
    /// cleared when the server refused the job or the job failed: the error is thrown, with the
    /// job's own wording for a failed job. The caller stores a success, clears the id in the same
    /// write, then acknowledges.
    private func runJob(
        _ messageId: String, _ column: WritableKeyPath<MessageRow, String?>,
        submit: (String) async throws -> JobView
    ) async throws -> (JobResult, String) {
        guard let row = try database.messages.row(messageId) else {
            throw PipelineError(.notFound, PipelineMessages.messageNotFound)
        }
        var jobId: String
        var view: JobView?
        if let attached = row[keyPath: column] {
            jobId = attached
            view = try await lookUp(jobId)
        } else {
            jobId = Self.newJobId()
            try setJob(messageId, column, jobId)
        }
        var resubmits = 0
        func again() throws {
            resubmits += 1
            if resubmits > options.maxJobResubmits {
                try? setJob(messageId, column, nil)
                throw ServerError(code: ServerError.jobLostCode)
            }
            jobId = Self.newJobId()
            try setJob(messageId, column, jobId)
            view = nil
        }
        while true {
            try Task.checkCancellation()
            var current: JobView
            if let view {
                current = view
            } else {
                do {
                    current = try await submit(jobId)
                } catch let e as ServerError where !e.isUnreachable {
                    // Refused: no job was made under this id.
                    try? setJob(messageId, column, nil)
                    throw e
                }
            }
            var forgotten = false
            while current.status == .running {
                do {
                    current = try await service.job(jobId, wait: options.pollWait)
                } catch let e as ServerError where e.code == "not_found" {
                    forgotten = true
                    break
                }
            }
            if forgotten {
                try again()
                continue
            }
            switch current.status {
            case .succeeded, .failed:
                let result: JobResult
                do {
                    result = try service.open(current)
                } catch {
                    await finishJob(messageId, column, jobId)
                    throw error
                }
                if current.status == .failed || result.kind == "error" {
                    await finishJob(messageId, column, jobId)
                    throw PipelineError(.server, result.error?.message ?? ServerMessages.internalError)
                }
                return (result, jobId)
            case .lost, .expired, .acknowledged, .running:
                try again()
            }
        }
    }

    /// The job's status now, or nil when the server does not know it (the create never arrived).
    private func lookUp(_ jobId: String) async throws -> JobView? {
        do {
            return try await service.job(jobId, wait: 0)
        } catch let e as ServerError where e.code == "not_found" {
            return nil
        }
    }

    private func setJob(_ messageId: String, _ column: WritableKeyPath<MessageRow, String?>, _ jobId: String?) throws {
        _ = try database.messages.update(messageId) { $0[keyPath: column] = jobId }
    }

    /// The job ended without a result to keep: forget it on the message and on the server.
    private func finishJob(_ messageId: String, _ column: WritableKeyPath<MessageRow, String?>, _ jobId: String) async {
        try? setJob(messageId, column, nil)
        await acknowledge(jobId)
    }

    /// Deletes the result on the server. Best effort: an unacknowledged result expires there.
    private func acknowledge(_ jobId: String) async {
        try? await service.acknowledge(jobId)
    }

    static func newJobId() -> String { UUID().uuidString.lowercased() }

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
