import SwiftUI
import TranslateGemini
import TranslatePipeline
import TranslateUI

/// Checking and storing a Gemini key (onboarding step 2 and Settings > Replace).
@MainActor
@Observable
final class KeyEntryModel {
    var key = ""
    private(set) var checking = false
    private(set) var result: KeyValidationResult?
    private(set) var saveError: String?
    /// The key was stored (possibly with a note, e.g. over its rate limit).
    private(set) var saved = false

    var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canCheck: Bool { !trimmedKey.isEmpty && !checking }

    /// Checks the key with Google (`GET /v1beta/models/{reasoningModel}`) and stores it when it works.
    func checkAndSave(_ model: AppModel) async {
        guard let env = model.env, canCheck else { return }
        checking = true
        saveError = nil
        result = nil
        let r = await env.validateKey(trimmedKey)
        checking = false
        result = r
        if r.canSave { store(model) }
    }

    /// Offline: store the key without checking it.
    func saveWithoutChecking(_ model: AppModel) {
        result = nil
        store(model)
    }

    private func store(_ model: AppModel) {
        do {
            try model.saveKey(trimmedKey)
            saved = true
        } catch {
            saveError = userMessage(error)
        }
    }

    func edited() {
        result = nil
        saveError = nil
        saved = false
    }
}

/// The key field with Paste, the link to AI Studio, the check and its outcome.
struct KeyEntryForm: View {
    @Environment(AppModel.self) private var appModel
    @Bindable var entry: KeyEntryModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SecureField("Paste your key", text: $entry.key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { Task { await entry.checkAndSave(appModel) } }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(Palette.insetFill, in: .rect(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Gemini API key")
                    .accessibilityIdentifier("key.field")
                PasteButton(payloadType: String.self) { strings in
                    if let s = strings.first {
                        entry.key = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("key.paste")
            }
            .onChange(of: entry.key) { entry.edited() }

            Link(destination: URL(string: "https://aistudio.google.com/apikey")!) {
                Label("Get a key at aistudio.google.com/apikey", systemImage: "arrow.up.right.square")
                    .font(.subheadline)
            }

            if let result = entry.result, let message = result.message {
                Label {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: result.canSave ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result.canSave ? Color.green : Color.red)
                }
                .font(.subheadline)
                .accessibilityIdentifier("key.message")
            }
            if let error = entry.saveError {
                ErrorBanner(error)
            }

            PrimaryButton(title: entry.checking ? "Checking…" : "Check and save", busy: entry.checking) {
                focused = false
                Task { await entry.checkAndSave(appModel) }
            }
            .disabled(!entry.canCheck)
            .accessibilityIdentifier("key.check")

            if entry.result == .offline {
                Button("Save without checking") { entry.saveWithoutChecking(appModel) }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("key.saveUnchecked")
            }
        }
    }
}

/// Settings > Replace: the same form in a sheet.
struct ReplaceKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entry = KeyEntryModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HintText("The new key replaces the one stored on this iPhone once Google accepts it.")
                    KeyEntryForm(entry: entry)
                }
                .padding()
            }
            .background(Palette.pageBackground)
            .navigationTitle("Replace key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .onChange(of: entry.saved) { _, saved in
                // A key that is over its rate limit is still saved; keep the note on screen briefly.
                guard saved else { return }
                if entry.result == .rateLimited {
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        dismiss()
                    }
                } else {
                    dismiss()
                }
            }
        }
    }
}
