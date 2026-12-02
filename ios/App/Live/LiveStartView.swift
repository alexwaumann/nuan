import AVFoundation
import SwiftUI
import TranslateCore
import TranslateMedia
import TranslatePipeline
import TranslateServerClient
import TranslateStore
import TranslateUI

/// "Talk in person": who you're with (a saved person, or someone new with a few quick choices),
/// the formality and the voices, then the conversation itself. Earlier conversations are listed
/// below.
struct LiveStartView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    /// The person to start with (People > Talk in person); nil starts with someone new.
    let initialContactId: String?

    @State private var contactId: String?
    @State private var newLang = Settings.defaults.otherLang
    @State private var newGender: SpeakerGender = .neutral
    @State private var newAge: RelativeAge = .peer
    @State private var register: Register = Settings.defaults.defaultRegister
    @State private var preferences: LivePreferences = .defaults
    @State private var session: LiveSession?
    @State private var micDenied = false
    @State private var startError: String?
    @State private var conversations: [LiveConversation] = []
    @State private var didApplyInitial = false

    private var contact: Contact? { app.contact(contactId) }

    private var person: LivePerson {
        if let contact { return LivePerson(contact) }
        return LivePerson(lang: newLang, gender: newGender, relativeAge: newAge)
    }

    private var defaults: (ownerWords: ServerVoice?, otherWords: ServerVoice?) {
        LiveVoices.defaults(catalog: app.voiceCatalog, ownerGender: app.settings.ownerGender, otherGender: person.gender)
    }

    private var ownerWordsVoice: ServerVoice? {
        LiveVoices.resolve(id: preferences.ownerWordsVoiceId, default: defaults.ownerWords, catalog: app.voiceCatalog)
    }

    private var otherWordsVoice: ServerVoice? {
        LiveVoices.resolve(id: preferences.otherWordsVoiceId, default: defaults.otherWords, catalog: app.voiceCatalog)
    }

    private var sameLanguage: Bool { person.lang == app.settings.ownerLang }

    var body: some View {
        Form {
            Section {
                PersonMenu(
                    title: "Who are you talking with?", contacts: app.contacts,
                    selection: Binding(get: { contactId }, set: { contactId = $0 }), emptyLabel: "Someone new",
                    identifier: "live.person")
                    .listRowSeparator(.hidden)
                if contact == nil {
                    LanguageMenu("Their language", selection: $newLang)
                        .accessibilityIdentifier("live.lang")
                    Picker("Their gender", selection: $newGender) {
                        ForEach([SpeakerGender.female, .male, .neutral], id: \.self) { Text($0.contactLabel).tag($0) }
                    }
                    .accessibilityIdentifier("live.gender")
                    Picker("Their age", selection: $newAge) {
                        ForEach([RelativeAge.older, .peer, .younger], id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Their age")
                    .accessibilityIdentifier("live.age")
                }
                RegisterMenu("Formality", selection: $register)
                    .accessibilityIdentifier("live.register")
            } footer: {
                if sameLanguage {
                    Text("They speak your language. Pick someone who speaks \(Format.languageName(app.settings.otherLang)), or change their language.")
                        .foregroundStyle(.red)
                } else {
                    Text("\(Format.languageName(app.settings.ownerLang)) ↔ \(Format.languageName(person.lang)). \(register.hintSentence). You can change the formality during the conversation.")
                }
            }

            Section {
                voiceRow("Your words", voice: ownerWordsVoice, identifier: "live.ownerVoice") { v in
                    save { $0.ownerWordsVoiceId = v.voiceId; $0.ownerWordsVoiceName = v.label }
                }
                voiceRow("Their words", voice: otherWordsVoice, identifier: "live.otherVoice") { v in
                    save { $0.otherWordsVoiceId = v.voiceId; $0.otherWordsVoiceName = v.label }
                }
            } header: {
                Text("Voices")
            } footer: {
                if app.voiceCatalog != nil, LiveVoices.candidates(app.voiceCatalog).isEmpty {
                    Text("Spoken translations aren't available right now. Translations still show on screen.")
                } else if let error = app.voiceCatalogError, app.voiceCatalog == nil {
                    Text(error)
                } else {
                    Text("Each half of the screen has its own switch for reading translations aloud.")
                }
            }

            if micDenied {
                Section {
                    Text(RecorderAdapter.deniedMessage)
                    Button("Open Settings", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .accessibilityIdentifier("live.openSettings")
                }
            }
            if let startError {
                Section { ErrorBanner(startError).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }

            Section {
                PrimaryButton(title: "Start", systemImage: "person.2.wave.2") { Task { await start() } }
                    .disabled(sameLanguage || session != nil)
                    .accessibilityIdentifier("live.start")
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            if !conversations.isEmpty {
                Section("Earlier conversations") {
                    ForEach(conversations) { c in
                        NavigationLink(value: Route.liveConversation(c.id)) {
                            LiveConversationRow(conversation: c)
                        }
                        .accessibilityIdentifier("live.history.row")
                    }
                }
            }
        }
        .navigationTitle("Talk in person")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $session) { s in
            LiveSessionView(session: s, otherName: contact?.name) { session = nil }
        }
        .task {
            if !didApplyInitial {
                didApplyInitial = true
                contactId = initialContactId
                newLang = app.settings.otherLang
                applyRegister()
                preferences = (try? app.env?.database.livePreferences.get()) ?? .defaults
            }
            if app.voiceCatalog == nil { await app.loadVoices() }
        }
        .task {
            guard let env = app.env else { return }
            do {
                for try await list in env.database.observeLiveConversations(limit: 30) { conversations = list }
            } catch {}
        }
        .onChange(of: contactId) { applyRegister() }
    }

    private func voiceRow(_ title: String, voice: ServerVoice?, identifier: String, pick: @escaping (ServerVoice) -> Void) -> some View {
        let voices = LiveVoices.candidates(app.voiceCatalog)
        return Menu {
            ForEach(voices) { v in
                Button {
                    pick(v)
                } label: {
                    if v == voice {
                        Label(VoiceWording.name(v), systemImage: "checkmark")
                    } else {
                        Text(VoiceWording.name(v))
                    }
                }
            }
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Text(voice.map(VoiceWording.name) ?? (app.loadingVoices ? "Loading…" : "None"))
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(Color.secondary)
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(voice.map(VoiceWording.name) ?? "None")
        .disabled(voices.isEmpty)
        .accessibilityIdentifier(identifier)
    }

    private func applyRegister() {
        register = contact?.defaultRegister ?? app.settings.defaultRegister
    }

    private func save(_ change: (inout LivePreferences) -> Void) {
        change(&preferences)
        _ = try? app.env?.database.livePreferences.update(change)
    }

    private func start() async {
        guard let env = app.env, session == nil else { return }
        startError = nil
        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            micDenied = true
            return
        case .undetermined:
            guard await AudioRecorder.requestPermission() else {
                micDenied = true
                return
            }
        default:
            break
        }
        micDenied = false
        let setup = LiveSession.Setup(
            owner: OwnerProfile(lang: app.settings.ownerLang, gender: app.settings.ownerGender), contactId: contact?.id,
            person: person, register: register, ownerWordsVoice: ownerWordsVoice?.choice, otherWordsVoice: otherWordsVoice?.choice)
        let s = LiveSession(
            setup: setup, live: env.live, audio: LiveAudioEngine(directory: env.paths.tmp), store: env.liveStore,
            preferences: preferences,
            savePreferences: { p in _ = try? env.database.livePreferences.update { $0 = p } })
        do {
            try s.start()
        } catch {
            startError = "The microphone couldn't start: \(error.localizedDescription)"
            return
        }
        session = s
    }
}

extension LiveSession: @retroactive Identifiable {
    public nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// One earlier conversation in a list.
struct LiveConversationRow: View {
    let conversation: LiveConversation

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(conversation.person.name ?? "Someone new")
                .font(.body.weight(.medium))
            Text("\(Format.relativeTime(conversation.createdAt)) · \(conversation.turnCount == 1 ? "1 turn" : "\(conversation.turnCount) turns")")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
