import Foundation
import Observation
import TranslateCore
import TranslateGemini
import TranslateMedia
import TranslatePipeline
import TranslateStore
import TranslateUI
import UniformTypeIdentifiers

/// Wording only the share extension uses.
enum ShareWording {
    static let noKey = "Add your Gemini API key in the Nuan app first."
    static let offline = "No internet connection. The message is saved; it will finish when you open Nuan."
    static let setup = "Nuan couldn't open its data. Open the Nuan app once, then try again."
    static let unreadable = "Nuan can't read what was shared. Share an audio file, a video or some text."
    static let saved = "Saved in History."
    static let openAppYourself = "Open the Nuan app to write your reply. It will start with this message."
}

/// State and actions of the share sheet. Everything runs through the shared pipeline; the message
/// lives in the shared database from the moment it is created.
@Observable
@MainActor
final class ShareModel {
    enum Phase: Equatable {
        case loading
        /// Nothing can be done; only Close. Nothing was created.
        case blocked(Blocker)
        /// The controls, before anything is created.
        case compose
        /// `createMessage` is running.
        case creating
        /// The message exists (in History); its progress and result.
        case message(String)
    }

    enum Blocker: Equatable {
        case noKey
        case setup
        case unreadable
        /// A media problem found before any network call (no audio track, unreadable, too large...).
        case media(String)

        var text: String {
            switch self {
            case .noKey: ShareWording.noKey
            case .setup: ShareWording.setup
            case .unreadable: ShareWording.unreadable
            case .media(let message): message
            }
        }
    }

    // MARK: State

    private(set) var phase: Phase = .loading
    private(set) var item: SharedItem?
    /// Probe of shared media (duration, whether it is a video).
    private(set) var probe: MediaProbeResult?
    private(set) var settings = Settings.defaults
    private(set) var contacts: [Contact] = []

    var direction: Direction = .understand
    var contactId: String? {
        didSet { if contactId != oldValue { applyPersonDefaults() } }
    }
    /// Tone, formality and "Generate audio" for a reply.
    var reply = ReplyDefaults(contact: nil, settings: .defaults)

    /// Creating the message failed (text: can be tried again).
    private(set) var createError: String?

    private(set) var snapshot: MessageSnapshot?
    /// The job stopped because there was no connection; the app finishes it later.
    private(set) var deferred = false
    private(set) var actionError: String?
    private(set) var actionBusy = false
    /// "Reply in Nuan" could not open the app; the owner is told to open it.
    private(set) var appDidNotOpen = false
    /// Files for the latest render.
    private(set) var renderMedia = RenderMedia.none

    @ObservationIgnored private var env: AppEnvironment?
    @ObservationIgnored private var observeTask: Task<Void, Never>?
    @ObservationIgnored private var jobTask: Task<Void, Never>?
    /// The host resigned active while a job ran; it is re-enqueued when the host is back.
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var finished = false

    var messageId: String? {
        if case .message(let id) = phase { return id }
        return nil
    }

    var isReply: Bool { direction == .reply }
    var contact: Contact? { contacts.first { $0.id == contactId } }

    /// Source and target language as the pipeline will derive them.
    var languages: (source: String, target: String) {
        let l = Defaults.langs(direction: direction, settings: settings, contactLang: contact?.lang)
        return (l.sourceLang, l.targetLang)
    }

    var primaryTitle: String {
        isReply ? "Write it in \(Format.languageName(languages.target))" : "What did they mean?"
    }

    // MARK: Loading

    /// Builds the environment, checks the key, reads the defaults and copies the shared item into
    /// Inbox. Any blocker stops here with nothing created.
    func load(providers: [NSItemProvider]) {
        Task { await loadNow(providers: providers) }
    }

    private func loadNow(providers: [NSItemProvider]) async {
        let env: AppEnvironment
        do {
            env = try ShareEnvironment.make()
        } catch {
            phase = .blocked(.setup)
            return
        }
        self.env = env
        // No key: say so and stop before copying anything.
        guard let key = try? env.keyStore.readKey(), !key.isEmpty else {
            phase = .blocked(.noKey)
            return
        }
        guard let (provider, type) = SharedItemLoader.pick(providers) else {
            phase = .blocked(.unreadable)
            return
        }
        let paths = env.paths
        let loaded: SharedItem
        do {
            loaded = try await SharedItemLoader.load(provider, type: type, paths: paths)
        } catch {
            phase = .blocked(.unreadable)
            return
        }
        if finished {
            discardSharedFile(loaded)
            return
        }
        if case .media(let file) = loaded {
            do {
                let result = try await MediaProbe.probe(file.url)
                try result.requireAudio()
                try Self.checkEstimatedSize(result, file: file)
                probe = result
            } catch {
                discardSharedFile(loaded)
                phase = .blocked(.media(userMessage(error)))
                return
            }
        }
        item = loaded
        settings = (try? env.database.settings.get()) ?? .defaults
        contacts = (try? env.database.contacts.list()) ?? []
        reply = ReplyDefaults(contact: nil, settings: settings)
        // Default person: whoever the most recent message was with.
        contactId = (try? env.database.contacts.lastUsedId()) ?? nil
        applyPersonDefaults()
        phase = .compose
    }

    /// The too-large check before extraction: the extracted track is AAC at 48 kbps (about 6 kB a
    /// second), so a long video is refused before minutes of work. A 10% margin leaves borderline
    /// files to the pipeline's exact check after extraction. Ogg passed through is checked as is.
    static func checkEstimatedSize(_ probe: MediaProbeResult, file: SharedFile) throws {
        switch probe.route {
        case .passthrough:
            try MediaLimits.checkRequestSize(audioFile: file.url)
        case .extract:
            guard let seconds = probe.durationSeconds else { return }
            let estimate = MediaLimits.estimatedRequestBytes(audioByteCount: Int(seconds * 6000))
            if Double(estimate) > Double(MediaLimits.maxRequestBytes) * 1.1 {
                throw MediaError(MediaMessages.tooLarge)
            }
        }
    }

    private func applyPersonDefaults() {
        // Tone stays per message; formality and audio follow the person, else the settings.
        let d = ReplyDefaults(contact: contact, settings: settings)
        reply.register = d.register
        reply.wantAudio = d.wantAudio
    }

    // MARK: Starting

    var canStart: Bool { phase == .compose && item != nil && env != nil }

    func start() {
        guard canStart, let env, let item else { return }
        phase = .creating
        createError = nil
        var input = CreateMessageInput(direction: direction, contactId: contactId)
        var file: URL?
        switch item {
        case .text(let text): input.text = text
        case .media(let f): file = f.url
        }
        if direction == .reply {
            input.tone = reply.tone
            input.register = reply.register
            input.wantAudio = reply.wantAudio
        }
        Task {
            do {
                let message = try await env.pipeline.createMessage(input, file: file)
                if case .media = item { self.item = nil }  // taken over by the pipeline
                begin(message.id)
            } catch {
                if case .media = item {
                    // createMessage removed the Inbox copy; there is nothing left to retry with.
                    self.item = nil
                    phase = .blocked(.media(userMessage(error)))
                } else {
                    createError = userMessage(error)
                    phase = .compose
                }
            }
        }
    }

    private func begin(_ id: String) {
        phase = .message(id)
        snapshot = try? env?.database.messages.get(id).map {
            MessageSnapshot(message: $0, renderPending: direction == .reply, inputPending: false)
        }
        observe(id)
        watchJob(id)
    }

    /// Follows the message in the database (this process's writes and the app's).
    private func observe(_ id: String) {
        observeTask?.cancel()
        guard let db = env?.database else { return }
        observeTask = Task { [weak self] in
            do {
                for try await snap in db.observeMessage(id) {
                    self?.apply(snap)
                }
            } catch {
                // Suspended or cancelled; `hostDidBecomeActive` starts a new observation.
            }
        }
    }

    /// Waits for this process's job on the message and notes an offline deferral.
    private func watchJob(_ id: String) {
        jobTask?.cancel()
        guard let runner = env?.runner else { return }
        jobTask = Task { [weak self] in
            let outcome = await runner.settle(id)
            guard !Task.isCancelled, let self else { return }
            if case .deferred = outcome { self.deferred = true }
        }
    }

    private func apply(_ snap: MessageSnapshot?) {
        snapshot = snap
        guard let snap, let env, let latest = Self.latestRender(snap.message) else {
            renderMedia = .none
            return
        }
        renderMedia = Self.media(for: latest, env: env)
    }

    static func latestRender(_ m: Message) -> Render? {
        m.renders.max { $0.createdAt < $1.createdAt }
    }

    static func media(for render: Render, env: AppEnvironment) -> RenderMedia {
        let audio = render.audioMediaId.flatMap { try? env.media.resolve($0) }?.url
        var card: URL?
        if case .present(let resolved)? = try? env.media.cardState(for: render) { card = resolved.url }
        let rebuild = card == nil && audio != nil ? cardBuilder(render, pipeline: env.pipeline) : nil
        return RenderMedia(audioURL: audio, videoCardURL: card, makeVideoCard: rebuild)
    }

    /// Rebuilds a missing audio card when a share target asks for it.
    nonisolated static func cardBuilder(_ render: Render, pipeline: Pipeline) -> @Sendable () async throws -> URL {
        {
            guard let resolved = try await pipeline.rebuildCardIfMissing(render) else {
                throw MediaError("The audio for this card is no longer on this iPhone.")
            }
            return resolved.url
        }
    }

    // MARK: Message actions

    /// Runs understanding again after a failure ("Try again").
    func retryUnderstanding() {
        guard let env, let id = messageId else { return }
        runAction {
            try await env.pipeline.reunderstand(id)
            self.deferred = false
            self.watchJob(id)
        }
    }

    /// Writes the reply (after a failed automatic render, or when the settings ask to confirm the
    /// meaning first).
    func writeReply() {
        guard let env, let id = messageId, let m = snapshot?.message else { return }
        let request = RenderRequest(
            targetLang: m.targetLang, tone: reply.tone, register: reply.register, wantAudio: reply.wantAudio)
        runAction {
            try await env.pipeline.requestRender(id, request)
            self.deferred = false
            self.watchJob(id)
        }
    }

    private func runAction(_ action: @escaping () async throws -> Void) {
        guard !actionBusy else { return }
        actionBusy = true
        actionError = nil
        Task {
            do { try await action() } catch { actionError = userMessage(error) }
            actionBusy = false
        }
    }

    /// The text to show for a message error, with the extension's own wording for a missing key.
    static func displayError(_ error: String) -> String {
        if error == GeminiMessages.missingKey { return ShareWording.noKey }
        if looksLikeRejectedKey(error) { return GeminiMessages.rejectedKey }
        return error
    }

    /// Works around TranslateGemini not recognising Google's array-wrapped error body
    /// (`[{"error": {...}}]`) from the Interactions endpoint: an invalid key then arrives as a raw
    /// "Model API error 400 ..." instead of `GeminiMessages.rejectedKey`.
    static func looksLikeRejectedKey(_ error: String) -> Bool {
        guard error.hasPrefix("Model API error 400") || error.hasPrefix("Model API error 403") else { return false }
        let text = error.lowercased()
        return text.contains("\"api_key_") || text.contains("api key not valid") || text.contains("api key expired")
            || text.contains("api key not found")
    }

    /// Whether "Try again" can help: not for media problems (the same file fails the same way), a
    /// missing original or a key problem.
    static func isRetryable(_ error: String) -> Bool {
        let final: Set<String> = [
            MediaMessages.unreadable, MediaMessages.videoWithoutAudio, MediaMessages.noAudioTrack,
            MediaMessages.silent, MediaMessages.tooLarge, MediaMessages.unsupportedFormat,
            PipelineMessages.originalGone, PipelineMessages.sourceAudioPurged,
            GeminiMessages.missingKey, GeminiMessages.rejectedKey,
        ]
        return !final.contains(error) && !error.hasPrefix(MediaMessages.extractionFailed(""))
            && !looksLikeRejectedKey(error)
    }

    // MARK: Lifecycle

    /// The host app is going to the background: stop the jobs (the message stays resumable, its
    /// lease is released) and suspend the database so the process is not killed for holding a lock.
    func hostWillResignActive() {
        guard !suspended, !finished, let env else { return }
        suspended = true
        let id = messageId
        ExpiringActivity.run("Pausing a translation") { [weak self] in
            if let id, await env.runner.isBusy(id) { await self?.markInterrupted() }
            await env.runner.cancelAll()
            AppDatabase.suspend()
        }
    }

    private func markInterrupted() { interrupted = true }

    /// The host is back: resume the database, refetch, and continue an interrupted job.
    func hostDidBecomeActive() {
        guard suspended, !finished else { return }
        suspended = false
        AppDatabase.resume()
        guard let env, let id = messageId else { return }
        _ = env.database.checkForExternalChanges()
        observe(id)
        if interrupted {
            interrupted = false
            Task {
                if await env.runner.enqueue(id) { watchJob(id) }
            }
        }
    }

    // MARK: Reply in the app

    /// Leaves the note the app reads to start a reply to this message. False when it could not.
    func leaveReplyHandoff() -> Bool {
        guard let env, let id = messageId else { return false }
        do {
            try ReplyHandoff.leave(messageId: id, in: env.paths)
            return true
        } catch {
            actionError = "Couldn't hand this message to the Nuan app. Open it from History there."
            return false
        }
    }

    func noteAppDidNotOpen() { appDidNotOpen = true }

    /// The sheet is closing: stop observing, cancel the jobs (the message stays resumable and the
    /// app finishes it), drop an unused Inbox copy, suspend the database.
    func finish() async {
        guard !finished else { return }
        finished = true
        observeTask?.cancel()
        jobTask?.cancel()
        // An Inbox copy nobody took over (closed before starting) goes now.
        if phase == .compose, let item { discardSharedFile(item) }
        guard let env else { return }
        await ExpiringActivity.protect("Saving a translation") {
            await env.runner.cancelAll()
            AppDatabase.suspend()
        }
    }

    private func discardSharedFile(_ item: SharedItem) {
        if case .media(let file) = item { try? FileManager.default.removeItem(at: file.url) }
    }
}
