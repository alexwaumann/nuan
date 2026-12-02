import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// Settings > Voice: the voice replies are spoken with, from Nuan's server (its catalog plus voices
/// granted to this iPhone), and samples of it. Every change is saved at once.
struct VoiceSettingsSection: View {
    @Environment(AppModel.self) private var app
    @Binding var saveError: String?

    var body: some View {
        Section {
            NavigationLink {
                VoicePickerView()
            } label: {
                LabeledContent("Voice", value: VoiceWording.currentLabel(app))
            }
            .accessibilityIdentifier("settings.voice")
            if let voice = VoiceWording.current(app) {
                VoiceSampleControls(voice: voice)
            } else if let error = app.voiceCatalogError, app.voiceCatalog == nil {
                ErrorBanner(error, busy: app.loadingVoices, onRetry: { Task { await app.loadVoices() } })
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        } header: {
            Text("Voice")
        } footer: {
            Text("Replies you ask audio for are spoken with this voice.")
        }
        .task { if app.voiceCatalog == nil { await app.loadVoices() } }
    }
}

/// The voices, grouped by provider, with a sample of each.
struct VoicePickerView: View {
    @Environment(AppModel.self) private var app
    @State private var saveError: String?

    var body: some View {
        List {
            if let saveError {
                Section { ErrorBanner(saveError).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            if let catalog = app.voiceCatalog {
                ForEach(VoiceWording.groups(catalog.voices), id: \.provider) { group in
                    Section {
                        ForEach(group.voices) { voice in
                            row(voice)
                        }
                    } header: {
                        Text(group.provider.displayName)
                    } footer: {
                        if group.voices.contains(where: \.granted) {
                            Text("“Yours” marks a voice made available to this iPhone only.")
                        }
                    }
                }
                if let voice = VoiceWording.current(app) {
                    Section("Sample") {
                        VoiceSampleControls(voice: voice)
                    }
                } else if app.selectedVoice != nil {
                    Section {
                        Text(ServerMessages.voiceNotAllowed).foregroundStyle(.secondary)
                    }
                }
            } else if let error = app.voiceCatalogError {
                Section {
                    ErrorBanner(error, busy: app.loadingVoices, onRetry: { Task { await app.loadVoices() } })
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else {
                Label {
                    Text("Loading voices…")
                } icon: {
                    ProgressView().controlSize(.small)
                }
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Voice")
        .refreshable { await app.loadVoices() }
        .task { await app.loadVoices() }
    }

    private func row(_ voice: ServerVoice) -> some View {
        Button {
            saveError = app.selectVoice(voice)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(voice.label).foregroundStyle(.primary)
                        if voice.granted {
                            Text("Yours")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.tint.opacity(0.15), in: .capsule)
                        }
                    }
                    if let detail = VoiceWording.detail(voice) {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if app.selectedVoice == voice.choice {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(app.selectedVoice == voice.choice ? .isSelected : [])
        .accessibilityIdentifier("voice.\(voice.provider.rawValue).\(voice.voiceId)")
    }
}

/// "Play sample (Thai)", "Play sample (English)" for the voice. Samples are recorded ahead of time
/// on the server (one per supported language) and kept on the phone after the first play.
struct VoiceSampleControls: View {
    @Environment(AppModel.self) private var app
    let voice: ServerVoice
    @State private var sample: Sample = .none

    enum Sample: Equatable {
        case none
        case loading(key: String)
        case ready(key: String, url: URL)
        case failed(key: String, message: String)
    }

    /// The owner's other language, the owner's own language, then the languages of saved people,
    /// each once, when the voice has a sample in it.
    private var languages: [String] {
        var out: [String] = []
        let wanted = [app.settings.otherLang, app.settings.ownerLang] + app.contacts.map(\.lang)
        for code in wanted where !out.contains(code) && voice.samples[code] != nil {
            out.append(code)
        }
        return out
    }

    private var prefix: String { voice.id + "|" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if languages.isEmpty {
                Text("No samples for this voice yet.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(alignment: .leading, spacing: 10) { buttons }
                }
            }
            switch sample {
            case .ready(let key, let url) where key.hasPrefix(prefix):
                AudioPlayerView(url: url, title: "Voice sample", autoplay: true)
                    .id(url)
            case .failed(let key, let message) where key.hasPrefix(prefix):
                ErrorBanner(message)
            default:
                EmptyView()
            }
        }
        .onChange(of: voice) { sample = .none }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(languages, id: \.self) { lang in
            let key = prefix + lang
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
            .accessibilityIdentifier("settings.voiceSample.\(lang)")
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
        let key = prefix + lang
        let voice = self.voice
        sample = .loading(key: key)
        Task {
            do {
                let url = try await pipeline.voiceSample(voice, lang: lang)
                if sample == .loading(key: key) { sample = .ready(key: key, url: url) }
            } catch {
                if sample == .loading(key: key) { sample = .failed(key: key, message: userMessage(error)) }
            }
        }
    }
}

/// How voices are listed.
enum VoiceWording {
    struct Group {
        var provider: ServerVoiceProvider
        var voices: [ServerVoice]
    }

    /// Gemini first, then ElevenLabs; the catalog's order within each.
    static func groups(_ voices: [ServerVoice]) -> [Group] {
        ServerVoiceProvider.allCases.compactMap { p in
            let v = voices.filter { $0.provider == p }
            return v.isEmpty ? nil : Group(provider: p, voices: v)
        }
    }

    /// "Roger, laid-back"; "Alex (yours)" for a voice granted to this iPhone.
    static func name(_ v: ServerVoice) -> String {
        if v.granted { return "\(v.label) (yours)" }
        return v.description.map { "\(v.label), \($0)" } ?? v.label
    }

    /// "firm · female-sounding".
    static func detail(_ v: ServerVoice) -> String? {
        let parts = [v.description, v.sound.map { "\($0)-sounding" }].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The selected voice as the catalog lists it, if it does.
    @MainActor static func current(_ app: AppModel) -> ServerVoice? {
        guard let choice = app.selectedVoice else { return nil }
        return app.voiceCatalog?.voices.first { $0.choice == choice }
    }

    /// "Kore · Gemini"; the stored name when the catalog is not loaded.
    @MainActor static func currentLabel(_ app: AppModel) -> String {
        if let v = current(app) { return "\(v.label) · \(v.provider.displayName)" }
        switch app.voicePreferences.provider {
        case .gemini:
            return "\(app.settings.voice) · Gemini"
        case .elevenLabs:
            guard let id = app.voicePreferences.elevenLabsVoiceId else { return "Choose a voice" }
            return "\(app.voicePreferences.elevenLabsVoiceName ?? id) · ElevenLabs"
        }
    }
}
