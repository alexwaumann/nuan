import SwiftUI
import TranslateCore

// Pickers as the web app has them (web Pickers.tsx): menus with the current value as their label.
// Each takes a title for VoiceOver and Forms; `ReplyControlsView` lays out the reply controls.

/// The tone options: "Auto" first, then the eight presets (no emoji).
public enum ToneOptions {
    public struct Option: Sendable, Hashable, Identifiable {
        public var choice: ToneChoice
        public var label: String
        public var description: String
        public var id: String { choice.rawValue }
    }

    public static let auto = Option(choice: .auto, label: "Auto", description: "Match the mood of what you wrote or said.")

    public static var all: [Option] {
        [auto] + Tones.all.map { Option(choice: .tone($0.id), label: $0.label, description: $0.description) }
    }

    public static func label(_ choice: ToneChoice) -> String {
        all.first { $0.choice == choice }?.label ?? choice.rawValue
    }
}

/// Tone menu: "Auto" then the presets, each with its description.
public struct ToneMenu: View {
    @Binding private var selection: ToneChoice
    private let title: String

    public init(_ title: String = "Tone", selection: Binding<ToneChoice>) {
        self.title = title
        _selection = selection
    }

    public var body: some View {
        OptionMenu(
            title, selection: $selection,
            options: ToneOptions.all.map { MenuOption(value: $0.choice, title: $0.label, subtitle: $0.description) })
    }
}

/// Formality menu over the four registers, each with who it suits.
public struct RegisterMenu: View {
    @Binding private var selection: Register
    private let title: String

    public init(_ title: String = "Formality", selection: Binding<Register>) {
        self.title = title
        _selection = selection
    }

    public var body: some View {
        OptionMenu(
            title, selection: $selection,
            options: Register.allCases.map { MenuOption(value: $0, title: $0.label, subtitle: $0.hintSentence) })
    }
}

/// Person menu: an empty choice ("No one in particular") then the contacts.
public struct ContactMenu: View {
    @Binding private var selection: String?
    private let title: String
    private let contacts: [Contact]
    private let emptyLabel: String

    /// - Parameter emptyLabel: The no-person option; "Loading…" while contacts load.
    public init(_ title: String, contacts: [Contact], selection: Binding<String?>, emptyLabel: String = "No one in particular") {
        self.title = title
        self.contacts = contacts
        self.emptyLabel = emptyLabel
        _selection = selection
    }

    public var body: some View {
        Picker(title, selection: $selection) {
            Text(emptyLabel).tag(String?.none)
            if !contacts.isEmpty { Divider() }
            ForEach(contacts) { c in
                Text(c.name).tag(String?.some(c.id))
            }
            // A selected id that is not in the list (deleted person) stays selectable instead of blank.
            if let id = selection, !contacts.contains(where: { $0.id == id }) {
                Text(emptyLabel).tag(String?.some(id))
            }
        }
    }
}

/// Language menu: "Thai · ไทย"; an unknown current code stays listed as itself.
public struct LanguageMenu: View {
    @Binding private var selection: String
    private let title: String
    private let languages: [LanguageInfo]

    public init(_ title: String, languages: [LanguageInfo] = Languages.list(), selection: Binding<String>) {
        self.title = title
        self.languages = languages
        _selection = selection
    }

    public var body: some View {
        Picker(title, selection: $selection) {
            ForEach(LanguageMenu.options(languages, current: selection), id: \.code) { o in
                Text(o.label).tag(o.code)
            }
        }
    }

    /// The listed options: every language, plus the current code when it is not one of them.
    nonisolated public static func options(_ languages: [LanguageInfo], current: String) -> [(code: String, label: String)] {
        var list = languages.map { (code: $0.code, label: UIFormat.languageOption($0)) }
        if !languages.contains(where: { $0.code == current }) { list.append((current, current)) }
        return list
    }
}

/// Voice menu with an audition: "Play sample" asks the caller for the sample file (generated on
/// first use, so it can take a few seconds) and plays it.
public struct VoiceMenu: View {
    @Binding private var selection: String
    private let title: String
    private let voices: [Voice]
    private let audition: (@Sendable (String) async throws -> URL)?

    @State private var sample: Sample = .none

    enum Sample: Equatable {
        case none
        case loading(voice: String)
        case ready(voice: String, url: URL)
        case failed(voice: String, message: String)
    }

    /// - Parameter audition: Returns a local file with the voice reading the sample sentence.
    public init(
        _ title: String = "Voice",
        voices: [Voice] = Voices.all,
        selection: Binding<String>,
        audition: (@Sendable (String) async throws -> URL)? = nil
    ) {
        self.title = title
        self.voices = voices
        self.audition = audition
        _selection = selection
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(title, selection: $selection) {
                ForEach(VoiceMenu.options(voices, current: selection), id: \.id) { o in
                    Text(o.label).tag(o.id)
                }
            }
            if audition != nil && !selection.isEmpty {
                auditionControls
                Hint("First play takes a few seconds to generate. Tone changes delivery, not the speaker.")
            }
        }
        .onChange(of: selection) { sample = .none }
    }

    @ViewBuilder private var auditionControls: some View {
        switch sample {
        case .ready(let voice, let url) where voice == selection:
            AudioPlayerView(url: url, title: "Voice sample", autoplay: true)
                .id(url)
        case .loading(let voice) where voice == selection:
            Label {
                Text("Play sample")
            } icon: {
                ProgressView().controlSize(.small)
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("Preparing the voice sample")
        default:
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    load(selection)
                } label: {
                    Label("Play sample", systemImage: "play.circle")
                }
                .buttonStyle(.bordered)
                if case .failed(let voice, let message) = sample, voice == selection {
                    ErrorBanner(message, onRetry: { load(selection) })
                }
            }
        }
    }

    private func load(_ voice: String) {
        guard let audition else { return }
        sample = .loading(voice: voice)
        Task {
            do {
                let url = try await audition(voice)
                if case .loading(let v) = sample, v == voice { sample = .ready(voice: voice, url: url) }
            } catch {
                if case .loading(let v) = sample, v == voice {
                    sample = .failed(voice: voice, message: error.localizedDescription)
                }
            }
        }
    }

    /// The listed voices, plus the current id when it is not a known voice ("Default" when empty).
    nonisolated public static func options(_ voices: [Voice], current: String) -> [(id: String, label: String)] {
        var list = voices.map { (id: $0.id, label: $0.label) }
        if !voices.contains(where: { $0.id == current }) { list.append((current, current.isEmpty ? "Default" : current)) }
        return list
    }

    /// For previews: a menu already showing a sample state.
    init(
        _ title: String = "Voice", voices: [Voice] = Voices.all, selection: Binding<String>, sample: Sample,
        audition: (@Sendable (String) async throws -> URL)?
    ) {
        self.init(title, voices: voices, selection: selection, audition: audition)
        _sample = State(initialValue: sample)
    }
}

struct MenuOption<Value: Hashable>: Hashable {
    var value: Value
    var title: String
    var subtitle: String
}

/// A menu picker whose options show a subtitle under the title. (A `.menu` Picker drops the
/// second line, so this is a `Menu` of checkmark toggles.) Looks like a menu Picker: a Form row with
/// the title and the value, or just the value with `.labelsHidden()`.
struct OptionMenu<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var options: [MenuOption<Value>]

    init(_ title: String, selection: Binding<Value>, options: [MenuOption<Value>]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    private var currentTitle: String { options.first { $0.value == selection }?.title ?? "" }

    var body: some View {
        LabeledContent {
            Menu {
                ForEach(options, id: \.value) { option in
                    Toggle(isOn: Binding(get: { selection == option.value }, set: { if $0 { selection = option.value } })) {
                        Text(option.title)
                        Text(option.subtitle)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(currentTitle)
                    Image(systemName: "chevron.up.chevron.down")
                        .imageScale(.small)
                        .fontWeight(.medium)
                }
            }
            .menuActionDismissBehavior(.automatic)
            .accessibilityLabel(title)
            .accessibilityValue(currentTitle)
        } label: {
            // The menu carries the title for VoiceOver; the visible label would repeat it.
            Text(title).accessibilityHidden(true)
        }
    }
}

// MARK: - Reply controls

/// The reply controls used by Compose and the share extension: tone and formality side by side,
/// then "Generate audio". Stacks vertically at accessibility text sizes.
public struct ReplyControlsView: View {
    @Binding private var tone: ToneChoice
    @Binding private var register: Register
    @Binding private var wantAudio: Bool
    private let disabled: Bool

    public init(tone: Binding<ToneChoice>, register: Binding<Register>, wantAudio: Binding<Bool>, disabled: Bool = false) {
        _tone = tone
        _register = register
        _wantAudio = wantAudio
        self.disabled = disabled
    }

    /// Bound to one `ReplyDefaults` value.
    public init(values: Binding<ReplyDefaults>, disabled: Bool = false) {
        self.init(tone: values.tone, register: values.register, wantAudio: values.wantAudio, disabled: disabled)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveStack(spacing: 12) {
                LabeledField("Tone") { ToneMenu(selection: $tone) }
                LabeledField("Formality") { RegisterMenu(selection: $register) }
            }
            Toggle("Generate audio", isOn: $wantAudio)
        }
        .disabled(disabled)
    }
}

/// A small label above a menu, the menu drawn as a full-width field (web `.field` + `.select`).
public struct LabeledField<Content: View>: View {
    private let label: String
    private let content: Content

    public init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            content
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Palette.insetFill, in: .rect(cornerRadius: 12, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Reply controls") {
    @Previewable @State var values = ReplyDefaults(contact: PreviewData.nok, settings: PreviewData.settings)
    VStack {
        ReplyControlsView(values: $values).cardStyle()
    }
    .padding()
    .background(Palette.pageBackground)
}

#Preview("Reply controls, accessibility size") {
    @Previewable @State var values = ReplyDefaults(contact: PreviewData.pBoy, settings: PreviewData.settings)
    ScrollView {
        ReplyControlsView(values: $values).cardStyle().padding()
    }
    .background(Palette.pageBackground)
    .dynamicTypeSize(.accessibility3)
}

#Preview("Pickers in a form") {
    @Previewable @State var contact: String? = PreviewData.nok.id
    @Previewable @State var lang = "th"
    @Previewable @State var voice = Voices.defaultVoice
    @Previewable @State var tone = ToneChoice.auto
    @Previewable @State var register = Register.casual
    Form {
        ContactMenu("To", contacts: PreviewData.contacts, selection: $contact)
        ContactMenu("From", contacts: [], selection: .constant(nil), emptyLabel: "Loading…")
        LanguageMenu("Their language", selection: $lang)
        ToneMenu(selection: $tone)
        RegisterMenu(selection: $register)
        VoiceMenu(selection: $voice) { _ in
            try await Task.sleep(for: .seconds(2))
            throw CancellationError()
        }
    }
}

#Preview("Voice sample states") {
    @Previewable @State var voice = "Kore"
    Form {
        VoiceMenu(selection: $voice, sample: .loading(voice: "Kore"), audition: { _ in URL(fileURLWithPath: "/") })
        VoiceMenu(
            selection: $voice, sample: .failed(voice: "Kore", message: "Couldn't reach Google. Check your connection."),
            audition: { _ in URL(fileURLWithPath: "/") })
    }
}
