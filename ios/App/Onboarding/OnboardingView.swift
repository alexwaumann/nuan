import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateUI

/// First run (and after the consent wording changes): consent, then the owner's languages and
/// gender. There is nothing to set up: Nuan's server does the work.
struct OnboardingView: View {
    enum Step: Int { case welcome, you }

    @Environment(AppModel.self) private var model
    @State private var step: Step = .welcome
    @State private var ownerLang = Settings.defaults.ownerLang
    @State private var otherLang = Settings.defaults.otherLang
    @State private var ownerGender = Settings.defaults.ownerGender
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .welcome: welcome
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
                    Text("Nuan")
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
            PrimaryButton(title: "Agree and continue") { step = .you }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .accessibilityIdentifier("onboarding.agree")
        }
    }

    private var youStep: some View {
        Form {
            Section {
                OwnerLanguageFields(ownerLang: $ownerLang, otherLang: $otherLang, ownerGender: $ownerGender)
            } header: {
                Text("You")
            } footer: {
                GenderHint(ownerLang: ownerLang)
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
        guard saveError == nil else { return }
        do {
            try model.finishOnboarding()
        } catch {
            saveError = userMessage(error)
        }
    }
}
