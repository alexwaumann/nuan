import Foundation
import Observation
import os
import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore

/// The four tabs.
nonisolated enum AppTab: String, Hashable, Sendable {
    case new, history, people, settings
}

/// Screens pushed onto a tab's navigation stack.
nonisolated enum Route: Hashable, Sendable {
    case message(String)
    /// Talk in person, optionally with this person.
    case live(contactId: String?)
    /// An earlier live conversation.
    case liveConversation(String)
}

/// What the New tab should start with: a direction, and optionally a person and the message being
/// replied to.
struct ComposeRequest: Equatable {
    var id = UUID()
    var direction: Direction
    var contactId: String?
    var replyTo: String?
}

/// The app's state: the environment, the observed settings and people, the tabs and navigation.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        /// The environment could not be built (no App Group container, database error).
        case unavailable(String)
        /// The current consent was not given yet, or the welcome steps are not finished.
        case onboarding
        case ready
    }

    private(set) var phase: Phase = .starting
    private(set) var env: AppEnvironment?
    let options: LaunchOptions

    // Observed from the database.
    private(set) var settings: Settings = .defaults
    private(set) var contacts: [Contact] = []
    private(set) var voicePreferences: VoicePreferences = .defaults

    // From Nuan's server (Settings).
    /// This iPhone's id on the server (the owner adds it to the server's admin list by hand).
    private(set) var deviceId: String?
    /// Plan, allowance and limits.
    private(set) var deviceStatus: DeviceStatus?
    private(set) var accountError: String?
    private(set) var loadingAccount = false
    /// The voice catalog plus this device's own voices.
    private(set) var voiceCatalog: VoiceCatalogResponse?
    private(set) var voiceCatalogError: String?
    private(set) var loadingVoices = false

    // Navigation.
    var selectedTab: AppTab = .new
    var newPath: [Route] = []
    var historyPath: [Route] = []
    var composeRequest: ComposeRequest?
    /// The History tab's person filter (People > "History with …" sets it).
    var historyFilter: String?

    @ObservationIgnored let activity: ContinuedProcessingActivity
    @ObservationIgnored let lifecycle: Lifecycle
    @ObservationIgnored private var observers: [Task<Void, Never>] = []
    @ObservationIgnored private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nuan", category: "app")

    init(options: LaunchOptions = .current) {
        self.options = options
        activity = ContinuedProcessingActivity(identifierPrefix: AppConfig.backgroundTaskPrefix)
        lifecycle = Lifecycle(activity: activity)
        if let tab = options.tab { selectedTab = tab }
        start()
    }

    // MARK: Start

    private func start() {
        do {
            let env = try Self.makeEnvironment(options: options, background: activity)
            self.env = env
            let runner = env.runner
            let lifecycle = self.lifecycle
            activity.configure(
                cancelJob: { id in await runner.cancel(id) },
                onIdle: { Task { @MainActor in lifecycle.jobsBecameIdle() } })
            if options.resetData { Consent.clear(in: env.paths) }
            if options.skipOnboarding, !Consent.isCurrent(in: env.paths) { try? Consent.record(in: env.paths) }
            // Keys from the bring-your-own-key versions are no longer used.
            if !options.useFakeProviders, LegacyAPIKeys.removeAll(accessGroup: AppConfig.keychainGroup) > 0 {
                log.info("Removed the API keys of an earlier version")
            }
            if options.seedHistory > 0 { Seed.history(count: options.seedHistory, in: env) }
            settings = (try? env.database.settings.get()) ?? .defaults
            contacts = (try? env.database.contacts.list()) ?? []
            voicePreferences = env.currentVoicePreferences()
            phase = Consent.isCurrent(in: env.paths) ? .ready : .onboarding
            observe(env)
        } catch {
            log.error("Could not open the app's storage: \(error.localizedDescription, privacy: .public)")
            phase = .unavailable(userMessage(error))
        }
    }

    static func makeEnvironment(options: LaunchOptions, background: any BackgroundActivity) throws -> AppEnvironment {
        guard let group = AppConfig.appGroup else {
            throw PipelineError(.invalid, "The App Group identifier is missing from Info.plist.")
        }
        let paths = try AppPaths.appGroup(group)
        if options.resetData {
            try? FileManager.default.removeItem(at: paths.root)
        }
        guard options.useFakeProviders else {
            return try .production(
                appGroup: group, keychainAccessGroup: AppConfig.keychainGroup, serverURL: AppConfig.serverURL, role: .app,
                background: background)
        }
        // UI-test mode: Nuan's server is replaced by an in-process one with fake models, on the real
        // container and database (with Darwin pings).
        try paths.prepare()
        let database = try AppDatabase.open(paths: paths, darwinName: AppDatabase.darwinName(forGroup: group))
        let delay = options.fakeDelay.map { Duration.milliseconds(Int($0 * 1000)) }
        let fakeSpeech = FakeSpeech(
            failure: options.fakeSpeechFails ? ProviderError("The fake speech provider is set to fail.") : nil,
            delay: delay)
        let service = LocalNuanService(
            reasoning: FakeReasoning(delay: delay, suggestedTone: .warm, englishRenders: true), speech: fakeSpeech,
            elevenLabsSpeech: fakeSpeech)
        return AppEnvironment(
            role: .app, paths: paths, database: database, service: service, background: background, usesFakeProviders: true)
    }

    private func observe(_ env: AppEnvironment) {
        let db = env.database
        observers = [
            Task { [weak self] in
                do {
                    for try await s in db.observeSettings() { self?.settings = s }
                } catch {}
            },
            Task { [weak self] in
                do {
                    for try await c in db.observeContacts() { self?.contacts = c }
                } catch {}
            },
            Task { [weak self] in
                do {
                    for try await p in db.observeVoicePreferences() { self?.voicePreferences = p }
                } catch {}
            },
        ]
    }

    // MARK: Lifecycle

    /// On launch and every activation: pick up the other process's writes, resume interrupted
    /// messages, sweep old media (at most hourly).
    func becameActive() {
        lifecycle.didBecomeActive()
        guard let env else { return }
        env.database.checkForExternalChanges()
        continueSharedReply()
        Task {
            do {
                let report = try await env.pipeline.recover()
                if !report.resumed.isEmpty || !report.failed.isEmpty {
                    log.info("Recovery: \(report.resumed.count) resumed, \(report.failed.count) failed")
                }
            } catch {
                log.error("Recovery failed: \(error.localizedDescription, privacy: .public)")
            }
            _ = try? await env.pipeline.runRetentionSweep()
        }
    }

    func enteredBackground() {
        lifecycle.didEnterBackground()
    }

    // MARK: Consent

    /// The welcome steps are done: records the consent and signs this iPhone in to the server in
    /// the background (so the first message does not wait for it).
    func finishOnboarding() throws {
        guard let env else { return }
        try Consent.record(in: env.paths)
        phase = .ready
        Task { await refreshAccount() }
    }

    // MARK: Server

    /// This device's id and plan (Settings).
    func refreshAccount() async {
        guard let env, !loadingAccount else { return }
        loadingAccount = true
        defer { loadingAccount = false }
        do {
            deviceId = try await env.service.deviceId()
            deviceStatus = try await env.service.status()
            accountError = nil
        } catch {
            accountError = userMessage(error)
        }
    }

    /// The voice catalog (Settings > Voice).
    func loadVoices() async {
        guard let env, !loadingVoices else { return }
        loadingVoices = true
        defer { loadingVoices = false }
        do {
            voiceCatalog = try await env.service.voices()
            voiceCatalogError = nil
        } catch {
            voiceCatalogError = userMessage(error)
        }
    }

    /// The voice replies are spoken with now.
    var selectedVoice: VoiceChoice? {
        Pipeline.voiceChoice(settings: settings, preferences: voicePreferences)
    }

    /// Makes `voice` the voice for replies. Returns an error message, or nil.
    @discardableResult
    func selectVoice(_ voice: ServerVoice) -> String? {
        switch voice.provider {
        case .gemini:
            if let error = updateSettings({ $0.voice = voice.voiceId }) { return error }
            return updateVoicePreferences { $0.provider = .gemini }
        case .elevenlabs:
            return updateVoicePreferences {
                $0.provider = .elevenLabs
                $0.elevenLabsVoiceId = voice.voiceId
                $0.elevenLabsVoiceName = voice.label
            }
        }
    }

    /// Saves a voice preference change at once. Returns an error message, or nil.
    @discardableResult
    func updateVoicePreferences(_ change: (inout VoicePreferences) -> Void) -> String? {
        guard let env else { return nil }
        do {
            voicePreferences = try env.database.voicePreferences.update(change)
            return nil
        } catch {
            return userMessage(error)
        }
    }

    // MARK: Settings

    /// Saves a settings change at once (Settings saves every change immediately).
    @discardableResult
    func updateSettings(_ change: (inout Settings) -> Void) -> String? {
        guard let env else { return nil }
        do {
            let before = settings
            settings = try env.database.settings.update(change)
            if settings.retentionDays != before.retentionDays {
                let pipeline = env.pipeline
                Task { _ = try? await pipeline.runRetentionSweep(force: true) }
            }
            return nil
        } catch {
            return userMessage(error)
        }
    }

    func contact(_ id: String?) -> Contact? {
        guard let id else { return nil }
        return contacts.first { $0.id == id }
    }

    // MARK: Navigation

    /// "Reply to this" and "Start one": open the New tab with these values.
    func compose(_ request: ComposeRequest) {
        composeRequest = request
        newPath = []
        selectedTab = .new
    }

    /// The share extension's "Reply in Nuan": start a reply to the message it left a note about.
    /// Called on every activation as well as for the nuan:// link, so it also works when the
    /// extension could not open the app and the owner opened it by hand.
    func continueSharedReply() {
        guard phase == .ready, let env, let id = ReplyHandoff.take(from: env.paths) else { return }
        env.database.checkForExternalChanges()
        guard let message = try? env.database.messages.get(id) else { return }
        compose(ComposeRequest(direction: .reply, contactId: message.contactId, replyTo: message.id))
    }

    /// "Talk in person" from People: the New tab with the conversation set up for this person.
    func talkInPerson(contactId: String?) {
        selectedTab = .new
        newPath = [.live(contactId: contactId)]
    }

    func showHistory(contactId: String?) {
        historyFilter = contactId
        historyPath = []
        selectedTab = .history
    }
}

/// `-SeedHistory n`: finished Understand messages, one minute apart, for paging checks.
enum Seed {
    static func history(count: Int, in env: AppEnvironment) {
        let db = env.database
        let now = Date()
        let request = StructuredRequest(system: "", prompt: "", schemaJSON: Data(), label: "understand")
        for i in 0..<count {
            let created = Timestamp.string(from: now.addingTimeInterval(-Double(count - i) * 60 - 3600))
            do {
                let m = try db.messages.create(
                    NewMessage(
                        contactId: nil, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .text,
                        inputText: "ข้อความที่ \(i + 1)", createdAt: created))
                var intent = FakeReasoning.sampleIntent(for: request)
                intent.transcript = "ข้อความที่ \(i + 1)"
                intent.gist = "Seeded message \(i + 1)"
                try db.messages.update(m.id) {
                    $0.intent = intent
                    $0.status = .ready
                }
            } catch {
                return
            }
        }
    }
}
