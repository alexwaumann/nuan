import SwiftUI
import TranslateCore
import TranslateUI

/// First run (ios/PLAN.md, "Onboarding and key"): consent, the key, then the owner's languages and
/// gender.
struct OnboardingView: View {
    enum Step: Int { case welcome, key, you }

    @Environment(AppModel.self) private var model
    @State private var step: Step = .welcome
    @State private var entry = KeyEntryModel()
    @State private var ownerLang = Settings.defaults.ownerLang
    @State private var otherLang = Settings.defaults.otherLang
    @State private var ownerGender = Settings.defaults.ownerGender
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .welcome: welcome
                case .key: keyStep
                case .you: youStep
                }
            }
            .animation(.default, value: step)
            .toolbar {
                if step != .welcome {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.backward") {
                            step = Step(rawValue: step.rawValue - 1) ?? .welcome
                        }
                        .accessibilityIdentifier("onboarding.back")
                    }
                }
            }
        }
        .onAppear {
            ownerLang = model.settings.ownerLang
            otherLang = model.settings.otherLang
            ownerGender = model.settings.ownerGender
        }
    }

    // MARK: Steps

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image("Mark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .clipShape(.rect(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
                    .padding(.top, 40)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Between")
                        .font(.largeTitle.bold())
                    Text("Understand what people mean, and say what you mean back.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Label {
                    Text(PrivacyWording.consent)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.tint)
                }
                .cardStyle()
                .accessibilityIdentifier("onboarding.consent")
            }
            .padding(.horizontal, 20)
        }
        .background(Palette.pageBackground)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Agree and continue") { step = .key }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .accessibilityIdentifier("onboarding.agree")
        }
    }

    private var keyStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your Gemini API key")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Between uses your own key from Google AI Studio. It is stored in this iPhone's Keychain and only sent to Google.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let existing = model.keyDisplay, !entry.saved {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(existing, systemImage: "key.fill")
                        Button("Keep this key") { step = .you }
                            .buttonStyle(.bordered)
                    }
                    .cardStyle()
                }
                KeyEntryForm(entry: entry)
                if entry.saved {
                    PrimaryButton(title: "Continue") { step = .you }
                        .accessibilityIdentifier("onboarding.keyContinue")
                }
            }
            .padding(20)
        }
        .background(Palette.pageBackground)
        .onChange(of: entry.saved) { _, saved in
            // Go on by itself unless there is a note to read (over the rate limit).
            if saved, entry.result != .rateLimited { step = .you }
        }
    }

    private var youStep: some View {
        Form {
            Section {
                OwnerLanguageFields(ownerLang: $ownerLang, otherLang: $otherLang, ownerGender: $ownerGender)
            } header: {
                Text("You")
            } footer: {
                Text(PrivacyWording.genderHint)
            }
            if let saveError {
                Section { ErrorBanner(saveError) }
            }
        }
        .navigationTitle("About you")
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Done") { finish() }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .accessibilityIdentifier("onboarding.done")
        }
    }

    private func finish() {
        saveError = model.updateSettings {
            $0.ownerLang = ownerLang
            $0.otherLang = otherLang
            $0.ownerGender = ownerGender
        }
        if saveError == nil { model.finishOnboarding() }
    }
}
