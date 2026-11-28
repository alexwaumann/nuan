import SwiftUI
import TranslateCore
import TranslateUI

/// Secondary small text under a field (web `.hint`).
struct HintText: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Small uppercase section title (web `.eyebrow`), a heading for VoiceOver.
struct Eyebrow: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A switch with a second line under its label (web `Toggle` with `hint`).
struct HintToggle: View {
    var title: String
    var hint: String?
    @Binding var isOn: Bool

    init(_ title: String, hint: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.hint = hint
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            if let hint { Text(hint) }
        }
    }
}

/// A full-width primary action (Liquid Glass prominent button).
struct PrimaryButton: View {
    var title: String
    var systemImage: String?
    var busy = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(.white)
                } else if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }
}

extension SpeakerGender {
    /// Contact form labels (web Contacts.tsx `GENDER_LABEL`).
    var contactLabel: String {
        switch self {
        case .female: "Female"
        case .male: "Male"
        case .neutral: "Not specified"
        }
    }

    /// Settings labels (web Settings.tsx).
    var ownerLabel: String {
        switch self {
        case .female: "Female"
        case .male: "Male"
        case .neutral: "Prefer neutral wording"
        }
    }
}

extension RelativeAge {
    /// Web Contacts.tsx `AGE_LABEL`.
    var label: String {
        switch self {
        case .older: "Older"
        case .peer: "Same age"
        case .younger: "Younger"
        case .unknown: "Not sure"
        }
    }
}

/// Plain gender and language pickers used by onboarding and Settings.
struct OwnerLanguageFields: View {
    @Binding var ownerLang: String
    @Binding var otherLang: String
    @Binding var ownerGender: SpeakerGender

    var body: some View {
        LanguageMenu("Your language", selection: $ownerLang)
            .accessibilityIdentifier("settings.ownerLang")
        LanguageMenu("Their language", selection: $otherLang)
            .accessibilityIdentifier("settings.otherLang")
        Picker("Your gender", selection: $ownerGender) {
            ForEach(SpeakerGender.allCases, id: \.self) { g in
                Text(g.ownerLabel).tag(g)
            }
        }
        .accessibilityIdentifier("settings.ownerGender")
    }
}

/// The consent text shown in onboarding and Settings.
enum PrivacyWording {
    static let consent =
        "Messages, voice notes and the audio of videos you add are sent to Google's Gemini API using your own key. If you turn on ElevenLabs voices, the text of each reply you generate audio for is also sent to ElevenLabs using your own ElevenLabs key, and ElevenLabs keeps it in your account's history. Nothing else is sent to ElevenLabs, and nothing else leaves this iPhone."
    /// Under the voice service choice in Settings.
    static let elevenLabsNote =
        "With ElevenLabs, the text of each reply you generate audio for is sent to ElevenLabs with your ElevenLabs key and kept in your ElevenLabs history. Gemini still reads and writes every message."
    static let genderHint = "Thai replies use gendered politeness particles (ครับ / ค่ะ) and pronouns."
}

/// The compose screen's person menu. TranslateUI's `ContactMenu` is a menu `Picker`, whose label
/// is clipped to the field's height at accessibility text sizes; this `Menu` label wraps instead.
struct PersonMenu: View {
    let title: String
    let contacts: [Contact]
    @Binding var selection: String?
    var emptyLabel = "No one in particular"
    var identifier = "personMenu"

    private var current: String {
        selection.flatMap { id in contacts.first { $0.id == id }?.name } ?? emptyLabel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Menu {
                Picker(title, selection: $selection) {
                    Text(emptyLabel).tag(String?.none)
                    ForEach(contacts) { c in
                        Text(c.name).tag(String?.some(c.id))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Text(current)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down")
                        .imageScale(.small)
                        .fontWeight(.medium)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(Palette.insetFill, in: .rect(cornerRadius: 12, style: .continuous))
                .contentShape(.rect)
            }
            .accessibilityLabel(title)
            .accessibilityValue(current)
            .accessibilityIdentifier(identifier)
        }
    }
}
