import SwiftUI
import TranslateCore
import TranslateGemini
import TranslatePipeline
import TranslateStore
import TranslateUI

/// The Settings tab (web Settings.tsx minus the Shortcut section): every change is saved at once.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var saveError: String?
    @State private var retentionText = ""
    @FocusState private var retentionFocused: Bool
    @State private var replacingKey = false
    @State private var confirmRemove = false
    @State private var testing = false
    @State private var testResult: KeyValidationResult?
    @State private var keyError: String?

    var body: some View {
        Form {
            if let saveError {
                Section { ErrorBanner(saveError).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }

            Section {
                OwnerLanguageFields(
                    ownerLang: binding(\.ownerLang), otherLang: binding(\.otherLang), ownerGender: binding(\.ownerGender))
            } header: {
                Text("You")
            } footer: {
                Text(PrivacyWording.genderHint)
            }

            Section {
                RegisterMenu("Default formality", selection: binding(\.defaultRegister))
                    .accessibilityIdentifier("settings.register")
            } header: {
                Text("Replies")
            } footer: {
                Text(app.settings.defaultRegister.hintSentence)
            }
            Section {
                HintToggle(
                    "Generate audio", hint: "When no person is selected, and the starting point for new people",
                    isOn: binding(\.defaultWantAudio))
                .accessibilityIdentifier("settings.audio")
                HintToggle(
                    "Check the meaning before writing",
                    hint: "Stop after reading what you mean, so you can adjust it before the reply is written",
                    isOn: binding(\.confirmIntentFirst))
                .accessibilityIdentifier("settings.confirmIntent")
            }

            VoiceSettingsSections(saveError: $saveError, geminiVoice: binding(\.voice), geminiAudition: audition)

            Section {
                LabeledContent("Keep audio and video for (days)") {
                    TextField("Days", text: $retentionText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 80)
                        .focused($retentionFocused)
                        .accessibilityLabel("Keep audio and video for (days)")
                        .accessibilityIdentifier("settings.retention")
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Audio and video older than this are deleted; text stays. 0 keeps everything.")
            }

            keySection

            Section {
                NavigationLink("Models") { ModelsView() }
                    .accessibilityIdentifier("settings.models")
            } header: {
                Text("Advanced")
            }

            Section {
                Label {
                    Text(PrivacyWording.consent)
                } icon: {
                    Image(systemName: "lock.shield").foregroundStyle(.tint)
                }
                .font(.subheadline)
            } header: {
                Text("Privacy")
            }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { retentionFocused = false }
            }
        }
        .onAppear { retentionText = String(app.settings.retentionDays) }
        .onChange(of: app.settings.retentionDays) { _, days in
            if !retentionFocused { retentionText = String(days) }
        }
        .onChange(of: retentionFocused) { _, focused in
            if !focused { commitRetention() }
        }
        .sheet(isPresented: $replacingKey, onDismiss: { testResult = nil }) {
            ReplaceKeySheet()
        }
        .confirmationDialog(
            "Remove the key from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { removeKey() }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("Between can't read or write messages until you add a key again.")
        }
    }

    // MARK: Key

    private var keySection: some View {
        Section {
            if let display = app.keyDisplay {
                Label(display, systemImage: "key.fill")
                    .accessibilityIdentifier("settings.keyDisplay")
            } else if let error = app.keyError {
                Text(error).foregroundStyle(.red)
            }
            if let testResult {
                Label {
                    Text(testResult.message ?? "The key works.")
                } icon: {
                    Image(systemName: testResult.canSave ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(testResult.canSave ? Color.green : Color.red)
                }
                .font(.subheadline)
                .accessibilityIdentifier("settings.keyTestResult")
            }
            if let keyError {
                Text(keyError).font(.subheadline).foregroundStyle(.red)
            }
            Button {
                Task { await testKey() }
            } label: {
                HStack {
                    Text(testing ? "Testing…" : "Test")
                    if testing {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(testing || app.keyDisplay == nil)
            .accessibilityIdentifier("settings.keyTest")
            Button("Replace") { replacingKey = true }
                .accessibilityIdentifier("settings.keyReplace")
            Button("Remove", role: .destructive) { confirmRemove = true }
                .accessibilityIdentifier("settings.keyRemove")
        } header: {
            Text("Gemini API key")
        }
    }

    private func testKey() async {
        guard let env = app.env else { return }
        testing = true
        keyError = nil
        testResult = nil
        defer { testing = false }
        do {
            guard let key = try env.keyStore.readKey() else { return }
            testResult = await env.validateKey(key)
        } catch {
            keyError = userMessage(error)
        }
    }

    private func removeKey() {
        do {
            try app.removeKey()
        } catch {
            keyError = userMessage(error)
        }
    }

    // MARK: Helpers

    private var audition: (@Sendable (String) async throws -> URL)? {
        guard let pipeline = app.env?.pipeline else { return nil }
        let lang = app.settings.otherLang
        return { voice in try await pipeline.voiceSample(voice: voice, lang: lang) }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(
            get: { app.settings[keyPath: keyPath] },
            set: { value in saveError = app.updateSettings { $0[keyPath: keyPath] = value } })
    }

    private func commitRetention() {
        let digits = retentionText.filter(\.isNumber)
        let days = max(0, Int(digits) ?? app.settings.retentionDays)
        retentionText = String(days)
        if days != app.settings.retentionDays {
            saveError = app.updateSettings { $0.retentionDays = days }
        }
    }
}

/// Settings > Advanced > Models: the three model ids, blank for the default.
struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @State private var reasoning = ""
    @State private var reasoningSmart = ""
    @State private var tts = ""
    @State private var elevenLabsModel = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                field("Reasoning model", text: $reasoning, placeholder: GeminiModels.defaultReasoning, id: "models.reasoning")
                field("Stronger model", text: $reasoningSmart, placeholder: GeminiModels.defaultReasoningSmart, id: "models.smart")
                field("Speech model", text: $tts, placeholder: GeminiModels.defaultTTS, id: "models.tts")
            } footer: {
                Text("Gemini model ids. Leave a field empty to use the default shown.")
            }
            ElevenLabsModelSection(model: $elevenLabsModel, onSubmit: save)
            if let error {
                Section { ErrorBanner(error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                Button("Reset to defaults") {
                    reasoning = ""
                    reasoningSmart = ""
                    tts = ""
                    elevenLabsModel = ""
                    save()
                }
                .disabled(app.modelOverrides.normalized == .none && app.voicePreferences.elevenLabsModel == nil)
                .accessibilityIdentifier("models.reset")
            }
        }
        .navigationTitle("Models")
        .onAppear {
            reasoning = app.modelOverrides.reasoning ?? ""
            reasoningSmart = app.modelOverrides.reasoningSmart ?? ""
            tts = app.modelOverrides.tts ?? ""
            elevenLabsModel = app.voicePreferences.elevenLabsModel ?? ""
        }
        .onDisappear { save() }
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .onSubmit { save() }
                .accessibilityLabel(title)
                .accessibilityIdentifier(id)
        }
    }

    private func save() {
        guard let env = app.env else { return }
        do {
            try env.database.modelOverrides.save(
                ModelOverrides(reasoning: reasoning, reasoningSmart: reasoningSmart, tts: tts))
            if let message = app.updateVoicePreferences({ $0.elevenLabsModel = elevenLabsModel }) {
                error = message
                return
            }
            error = nil
        } catch {
            self.error = userMessage(error)
        }
    }
}
