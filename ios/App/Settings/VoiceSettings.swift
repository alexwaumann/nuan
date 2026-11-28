import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// Settings > Voice: who voices replies (Gemini or ElevenLabs) and the voice. With ElevenLabs, also
/// the ElevenLabs key section. Every change is saved at once.
struct VoiceSettingsSections: View {
    @Environment(AppModel.self) private var app
    @Binding var saveError: String?
    /// The Gemini voice (`Settings.voice`) and its audition.
    var geminiVoice: Binding<String>
    var geminiAudition: (@Sendable (String) async throws -> URL)?

    var body: some View {
        Section {
            Picker("Voice service", selection: providerBinding) {
                ForEach(VoiceProvider.allCases, id: \.self) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .accessibilityIdentifier("settings.voiceProvider")
            switch app.voicePreferences.provider {
            case .gemini:
                VoiceMenu(selection: geminiVoice, audition: geminiAudition)
                    .accessibilityIdentifier("settings.voice")
            case .elevenLabs:
                ElevenLabsVoicePicker()
            }
        } header: {
            Text("Voice")
        } footer: {
            switch app.voicePreferences.provider {
            case .gemini: Text("Gemini voices your replies, using your Gemini key.")
            case .elevenLabs: Text(PrivacyWording.elevenLabsNote)
            }
        }
        if app.voicePreferences.provider == .elevenLabs {
            ElevenLabsKeySection()
        }
    }

    private var providerBinding: Binding<VoiceProvider> {
        Binding(
            get: { app.voicePreferences.provider },
            set: { value in saveError = app.updateVoicePreferences { $0.provider = value } })
    }
}

// MARK: - Voice picker

/// The voices in the owner's ElevenLabs account (clones show up here too), with samples in the
/// owner's other language and in English.
struct ElevenLabsVoicePicker: View {
    @Environment(AppModel.self) private var app
    @State private var voices: [ElevenLabsVoice]?
    @State private var loadError: String?
    @State private var loading = false
    @State private var saveError: String?

    var body: some View {
        if app.elevenLabsKeyDisplay == nil {
            Text("Add your ElevenLabs API key below to choose a voice.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.elevenLabsVoiceNeedsKey")
        } else {
            content
                .task(id: app.elevenLabsKeyDisplay) { await load() }
        }
    }

    @ViewBuilder private var content: some View {
        if let voices {
            Picker("Voice", selection: selection) {
                Text("Choose a voice").tag(String?.none)
                // Menus show one line per option, like the Gemini voices ("Roger — Male · American").
                ForEach(options(voices), id: \.id) { v in
                    Text(v.details.isEmpty ? v.shortName : "\(v.shortName) — \(v.details)")
                        .tag(String?.some(v.id))
                }
            }
            .accessibilityIdentifier("settings.elevenLabsVoice")
            if let saveError { Text(saveError).font(.subheadline).foregroundStyle(.red) }
            if let id = app.voicePreferences.elevenLabsVoiceId {
                ElevenLabsSampleControls(voice: id)
            }
            Text("Voices from your ElevenLabs account. A voice you clone on elevenlabs.io shows up here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if let loadError {
            ErrorBanner(loadError, busy: loading, onRetry: { Task { await load() } })
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        } else {
            Label {
                Text("Loading your voices…")
            } icon: {
                ProgressView().controlSize(.small)
            }
            .foregroundStyle(.secondary)
        }
    }

    /// The account's voices, plus the saved one when it is no longer in the list.
    private func options(_ voices: [ElevenLabsVoice]) -> [ElevenLabsVoice] {
        let p = app.voicePreferences
        guard let id = p.elevenLabsVoiceId, !voices.contains(where: { $0.id == id }) else { return voices }
        return voices + [
            ElevenLabsVoice(id: id, name: "\(p.elevenLabsVoiceName.map(ElevenLabsVoice.shortName(of:)) ?? id) (not in your account)")
        ]
    }

    private var selection: Binding<String?> {
        Binding(
            get: { app.voicePreferences.elevenLabsVoiceId },
            set: { id in
                let name = id.flatMap { id in voices?.first { $0.id == id }?.name }
                saveError = app.updateVoicePreferences { p in
                    let keptName = id == p.elevenLabsVoiceId ? p.elevenLabsVoiceName : nil
                    p.elevenLabsVoiceId = id
                    p.elevenLabsVoiceName = name ?? keptName
                }
            })
    }

    private func load() async {
        guard let env = app.env else { return }
        loading = true
        defer { loading = false }
        do {
            voices = try await env.elevenLabs.voices()
            loadError = nil
        } catch {
            if voices == nil { loadError = userMessage(error) }
        }
    }
}

/// "Play sample (Thai)" and "Play sample (English)" for an ElevenLabs voice.
struct ElevenLabsSampleControls: View {
    @Environment(AppModel.self) private var app
    let voice: String
    @State private var sample: Sample = .none

    enum Sample: Equatable {
        case none
        case loading(key: String)
        case ready(key: String, url: URL)
        case failed(key: String, message: String)
    }

    /// The owner's other language, English, and the owner's own language (each once), so both
    /// Thai and English are always offered.
    private var languages: [String] {
        var out: [String] = []
        for code in [app.settings.otherLang, "en", app.settings.ownerLang] where !out.contains(code) { out.append(code) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
            switch sample {
            case .ready(let key, let url) where key.hasPrefix(voice + "|"):
                AudioPlayerView(url: url, title: "Voice sample", autoplay: true)
                    .id(url)
            case .failed(let key, let message) where key.hasPrefix(voice + "|"):
                ErrorBanner(message)
            default:
                EmptyView()
            }
            Text("The first play of each sample takes a few seconds and uses a few ElevenLabs credits.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onChange(of: voice) { sample = .none }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(languages, id: \.self) { lang in
            let key = "\(voice)|\(lang)"
            Button {
                load(lang)
            } label: {
                if sample == .loading(key: key) {
                    Label {
                        Text(title(lang))
                    } icon: {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    Label(title(lang), systemImage: "play.circle")
                }
            }
            .buttonStyle(.bordered)
            .disabled(isLoading)
            .accessibilityIdentifier("settings.elevenLabsSample.\(lang)")
        }
    }

    private var isLoading: Bool {
        if case .loading = sample { return true }
        return false
    }

    private func title(_ lang: String) -> String {
        "Play sample (\(Languages.get(lang)?.name ?? lang))"
    }

    private func load(_ lang: String) {
        guard let pipeline = app.env?.pipeline else { return }
        let key = "\(voice)|\(lang)"
        let voice = self.voice
        sample = .loading(key: key)
        Task {
            do {
                let url = try await pipeline.voiceSample(voice: voice, lang: lang, provider: .elevenLabs)
                if sample == .loading(key: key) { sample = .ready(key: key, url: url) }
            } catch {
                if sample == .loading(key: key) { sample = .failed(key: key, message: userMessage(error)) }
            }
        }
    }
}

// MARK: - Key

/// Settings > ElevenLabs API key: add, "Key ending in ....abcd", Test (plan and credits), Replace, Remove.
struct ElevenLabsKeySection: View {
    @Environment(AppModel.self) private var app
    @State private var editing = false
    @State private var confirmRemove = false
    @State private var testing = false
    @State private var check: ElevenLabsKeyCheck?
    @State private var keyError: String?

    var body: some View {
        Section {
            if let display = app.elevenLabsKeyDisplay {
                Label(display, systemImage: "key.fill")
                    .accessibilityIdentifier("settings.elevenLabsKeyDisplay")
            } else if let error = app.elevenLabsKeyError {
                Text(error).foregroundStyle(.red)
            }
            if let check {
                ElevenLabsCheckResult(check: check)
                    .accessibilityIdentifier("settings.elevenLabsKeyTestResult")
            }
            if let keyError {
                Text(keyError).font(.subheadline).foregroundStyle(.red)
            }
            if app.elevenLabsKeyDisplay == nil {
                Button("Add key") { editing = true }
                    .accessibilityIdentifier("settings.elevenLabsKeyAdd")
            } else {
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text(testing ? "Testing…" : "Test")
                        if testing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(testing)
                .accessibilityIdentifier("settings.elevenLabsKeyTest")
                Button("Replace") { editing = true }
                    .accessibilityIdentifier("settings.elevenLabsKeyReplace")
                Button("Remove", role: .destructive) { confirmRemove = true }
                    .accessibilityIdentifier("settings.elevenLabsKeyRemove")
            }
        } header: {
            Text("ElevenLabs API key")
        } footer: {
            Text(
                "Stored in this iPhone's Keychain and only sent to ElevenLabs. The key needs these permissions: text to speech, voices: read, user: read."
            )
        }
        .sheet(isPresented: $editing) {
            ElevenLabsKeySheet(replacing: app.elevenLabsKeyDisplay != nil) { result in check = result }
        }
        .confirmationDialog(
            "Remove the ElevenLabs key from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { remove() }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("Replies won't get ElevenLabs audio until you add a key again or switch the voice service to Gemini.")
        }
    }

    private func test() async {
        guard let env = app.env else { return }
        testing = true
        keyError = nil
        check = nil
        defer { testing = false }
        do {
            guard let key = try env.elevenLabsKeyStore.readKey() else { return }
            check = await env.checkElevenLabsKey(key)
        } catch {
            keyError = userMessage(error)
        }
    }

    private func remove() {
        do {
            try app.removeElevenLabsKey()
            check = nil
        } catch {
            keyError = userMessage(error)
        }
    }
}

/// The outcome of a check: the message, and the plan with this month's credits when known.
struct ElevenLabsCheckResult: View {
    let check: ElevenLabsKeyCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(check.message ?? "The key works.").fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: check.canSave ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(check.canSave ? Color.green : Color.red)
            }
            if let s = check.subscription {
                Text("\(s.planName) · \(s.usage)")
                    .foregroundStyle(.secondary)
                    .padding(.leading, 30)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// Adding or replacing the ElevenLabs key: the field with Paste, a link to the key page, the check.
struct ElevenLabsKeySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let replacing: Bool
    /// Called with the check of the saved key.
    var onSaved: (ElevenLabsKeyCheck?) -> Void

    @State private var key = ""
    @State private var checking = false
    @State private var result: ElevenLabsKeyCheck?
    @State private var saveError: String?
    @FocusState private var focused: Bool

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HintText(
                        replacing
                            ? "The new key replaces the one stored on this iPhone once ElevenLabs accepts it."
                            : "Between uses your own ElevenLabs key only to voice replies. It is stored in this iPhone's Keychain and only sent to ElevenLabs."
                    )
                    HStack(spacing: 10) {
                        SecureField("Paste your key", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused)
                            .submitLabel(.done)
                            .onSubmit { Task { await checkAndSave() } }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)
                            .background(Palette.insetFill, in: .rect(cornerRadius: 12, style: .continuous))
                            .accessibilityLabel("ElevenLabs API key")
                            .accessibilityIdentifier("elevenLabsKey.field")
                        PasteButton(payloadType: String.self) { strings in
                            if let s = strings.first { key = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("elevenLabsKey.paste")
                    }
                    .onChange(of: key) {
                        result = nil
                        saveError = nil
                    }
                    Link(destination: URL(string: "https://elevenlabs.io/app/developers/api-keys")!) {
                        Label("Create a key at elevenlabs.io", systemImage: "arrow.up.right.square")
                            .font(.subheadline)
                    }
                    HintText("When you create the key, allow text to speech, voices: read and user: read.")
                    if let result, result.message != nil {
                        ElevenLabsCheckResult(check: result)
                            .accessibilityIdentifier("elevenLabsKey.message")
                    }
                    if let saveError { ErrorBanner(saveError) }
                    PrimaryButton(title: checking ? "Checking…" : "Check and save", busy: checking) {
                        focused = false
                        Task { await checkAndSave() }
                    }
                    .disabled(trimmed.isEmpty || checking)
                    .accessibilityIdentifier("elevenLabsKey.check")
                    if result == .offline {
                        Button("Save without checking") { save(nil) }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("elevenLabsKey.saveUnchecked")
                    }
                }
                .padding()
            }
            .background(Palette.pageBackground)
            .navigationTitle(replacing ? "Replace ElevenLabs key" : "ElevenLabs key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }

    private func checkAndSave() async {
        guard let env = app.env, !trimmed.isEmpty, !checking else { return }
        checking = true
        saveError = nil
        result = nil
        let r = await env.checkElevenLabsKey(trimmed)
        checking = false
        result = r
        if r.canSave { save(r) }
    }

    private func save(_ check: ElevenLabsKeyCheck?) {
        do {
            try app.saveElevenLabsKey(trimmed)
            onSaved(check)
            if let check, check.message != nil {
                // Keep a note (out of credits, busy) on screen briefly before closing.
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    dismiss()
                }
            } else {
                dismiss()
            }
        } catch {
            saveError = userMessage(error)
        }
    }
}

/// Settings > Advanced > Models: the ElevenLabs model id.
struct ElevenLabsModelSection: View {
    @Binding var model: String
    var onSubmit: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Voice model").font(.subheadline).foregroundStyle(.secondary)
                TextField(ElevenLabsSpeech.defaultModel, text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onSubmit(onSubmit)
                    .accessibilityLabel("ElevenLabs voice model")
                    .accessibilityIdentifier("models.elevenLabs")
            }
        } header: {
            Text("ElevenLabs")
        } footer: {
            Text(
                "Used only when ElevenLabs voices your replies. Leave empty for \(ElevenLabsSpeech.defaultModel). Thai needs eleven_v4, eleven_v4_turbo, eleven_v3 or eleven_v3_conversational."
            )
        }
    }
}
