import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// The Settings tab: every change is saved at once.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var saveError: String?
    @State private var retentionText = ""
    @FocusState private var retentionFocused: Bool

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
                GenderHint(ownerLang: app.settings.ownerLang)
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

            VoiceSettingsSection(saveError: $saveError)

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

            ThisDeviceSection()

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
    }

    // MARK: Helpers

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

/// Settings > This iPhone: the id the server knows this iPhone by (the owner adds it to the
/// server's admin list by hand) and the plan with the allowance used.
struct ThisDeviceSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Section {
            if let id = app.deviceId {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Device ID").font(.subheadline).foregroundStyle(.secondary)
                    Text(id)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("settings.deviceId")
                    CopyButton(id, label: "Copy ID", accessibilityLabel: "Copy device ID", prominence: .small)
                        .accessibilityIdentifier("settings.copyDeviceId")
                }
            }
            if let status = app.deviceStatus {
                LabeledContent("Plan", value: PlanWording.planName(status))
                    .accessibilityIdentifier("settings.plan")
                if let allowance = status.allowance {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: allowance.usedFraction) {
                            Text("Used this month")
                        } currentValueLabel: {
                            Text(PlanWording.used(allowance))
                        }
                        .accessibilityIdentifier("settings.allowance")
                    }
                }
            }
            if let error = app.accountError {
                ErrorBanner(error, busy: app.loadingAccount, onRetry: { Task { await app.refreshAccount() } })
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } else if app.deviceId == nil {
                Label {
                    Text("Connecting to Nuan's server…")
                } icon: {
                    ProgressView().controlSize(.small)
                }
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("This iPhone")
        } footer: {
            Text("Nuan knows this iPhone only by this ID, made from a key that stays on the phone. There is no account.")
        }
        .task { await app.refreshAccount() }
    }
}

/// Wording for the plan and allowance.
enum PlanWording {
    static func planName(_ status: DeviceStatus) -> String {
        status.isUnlimited ? "Unlimited" : (status.plan == "standard" ? "Standard" : status.plan.capitalized)
    }

    /// "12% of this month's allowance".
    static func used(_ allowance: DeviceStatus.Allowance) -> String {
        "\(Int((allowance.usedFraction * 100).rounded()))% of this month's allowance"
    }
}
