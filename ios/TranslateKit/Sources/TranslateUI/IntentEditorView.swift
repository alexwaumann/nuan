import Observation
import SwiftUI
import TranslateCore

/// State of the intent editor: the draft, validation and saving (web IntentEditor.tsx).
@MainActor
@Observable
public final class IntentEditorModel {
    /// What a save attempt led to.
    public enum Outcome: Sendable, Equatable {
        /// Nothing changed; the editor should simply close (the web calls `onCancel`).
        case unchanged
        /// The patch was saved; close the editor.
        case saved(IntentPatch)
        /// The draft is invalid; `error` says why.
        case invalid
        /// `onSave` reported failure; `error` asks to try again and the draft is kept.
        case failed
    }

    /// Shown when `onSave` returns false.
    public static let saveFailedMessage = "Couldn't save. Your edits are still here — try again."

    public let original: Intent
    public let whose: IntentPerspective
    public var draft: IntentDraft
    public private(set) var error: String?
    public private(set) var saving = false

    public init(intent: Intent, whose: IntentPerspective) {
        original = intent
        self.whose = whose
        draft = IntentDraft(intent)
    }

    /// Whether the draft differs from the intent (before trimming).
    public var hasChanges: Bool { draft != IntentDraft(original) }

    /// Builds the patch with `IntentPatch.build` and hands it to `onSave` (which returns whether it
    /// was stored). Does nothing while a save is running.
    @discardableResult
    public func save(_ onSave: (IntentPatch) async -> Bool) async -> Outcome {
        guard !saving else { return .failed }
        error = nil
        let patch: IntentPatch?
        do {
            patch = try IntentPatch.build(original: original, draft: draft)
        } catch {
            self.error = error.message
            return .invalid
        }
        guard let patch else { return .unchanged }
        saving = true
        let ok = await onSave(patch)
        saving = false
        if ok { return .saved(patch) }
        error = Self.saveFailedMessage
        return .failed
    }

    // MARK: List editing

    public func addSpeechAct() {
        draft.speechActs.append(SpeechAct(type: .inform, content: "", needsReply: false))
    }

    public func removeSpeechAct(at index: Int) {
        guard draft.speechActs.indices.contains(index) else { return }
        draft.speechActs.remove(at: index)
    }

    public func addImplied() { draft.implied.append("") }

    public func removeImplied(at index: Int) {
        guard draft.implied.indices.contains(index) else { return }
        draft.implied.remove(at: index)
    }

    public func addMustPreserve() { draft.mustPreserve.append("") }

    public func removeMustPreserve(at index: Int) {
        guard draft.mustPreserve.indices.contains(index) else { return }
        draft.mustPreserve.remove(at: index)
    }
}

/// Edit the patchable fields of an intent. Built for a sheet: it brings its own navigation bar with
/// Cancel and Save. `onSave` stores the patch and returns whether that worked; on success, or when
/// nothing changed, `onDone` is called so the presenter can dismiss.
public struct IntentEditorView: View {
    @State private var model: IntentEditorModel
    private let onCancel: () -> Void
    private let onSave: (IntentPatch) async -> Bool

    public init(
        intent: Intent,
        whose: IntentPerspective,
        onCancel: @escaping () -> Void,
        onSave: @escaping (IntentPatch) async -> Bool
    ) {
        _model = State(initialValue: IntentEditorModel(intent: intent, whose: whose))
        self.onCancel = onCancel
        self.onSave = onSave
    }

    /// For previews and tests: an editor over an existing model (e.g. one already showing an error).
    public init(model: IntentEditorModel, onCancel: @escaping () -> Void, onSave: @escaping (IntentPatch) async -> Bool) {
        _model = State(initialValue: model)
        self.onCancel = onCancel
        self.onSave = onSave
    }

    public var body: some View {
        NavigationStack {
            IntentEditorForm(model: model)
                .navigationTitle(IntentWording.editorTitle(model.whose))
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel, action: onCancel)
                            .disabled(model.saving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(model.saving ? "Saving…" : "Save", role: .confirm) {
                            Task {
                                switch await model.save(onSave) {
                                case .unchanged: onCancel()
                                case .saved, .invalid, .failed: break
                                }
                            }
                        }
                        .disabled(model.saving)
                    }
                }
        }
        .interactiveDismissDisabled(model.hasChanges || model.saving)
    }
}

/// The form itself, without navigation chrome.
struct IntentEditorForm: View {
    @Bindable var model: IntentEditorModel

    var body: some View {
        Form {
            if let error = model.error {
                Section {
                    ErrorBanner(error)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

            Section("Summary") {
                TextField("Summary", text: $model.draft.gist, axis: .vertical)
                    .lineLimit(3...8)
                    .labelsHidden()
            }

            if model.whose == .mine {
                StringListSection(
                    label: IntentWording.Titles.mustKeep, placeholder: "A name, time, amount, promise…",
                    items: $model.draft.mustPreserve, onAdd: model.addMustPreserve, onRemove: model.removeMustPreserve)
            }

            Section("Feeling") {
                TextField("Main feeling", text: $model.draft.emotion.primary)
                    .accessibilityLabel("Main feeling")
                Picker("Intensity", selection: $model.draft.emotion.intensity) {
                    ForEach(1...3, id: \.self) { n in
                        Text(IntentWording.intensityDots(n))
                            .accessibilityLabel("\(n) of 3")
                            .tag(n)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Intensity")
                TextField("Why — what shows it", text: $model.draft.emotion.evidence, axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityLabel("Why (evidence)")
            }

            Section {
                Picker("Formality", selection: $model.draft.stance.register) {
                    ForEach(Register.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("How direct", selection: $model.draft.stance.directness) {
                    ForEach(Intent.Directness.allCases, id: \.self) { Text(IntentWording.directnessLabel($0)).tag($0) }
                }
                Picker("Meant as", selection: $model.draft.stance.sincerity) {
                    ForEach(Intent.Sincerity.allCases, id: \.self) { Text(IntentWording.sincerityLabel($0)).tag($0) }
                }
            }

            speechActs

            StringListSection(
                label: IntentWording.Titles.implied, placeholder: "Something meant but not said",
                items: $model.draft.implied, onAdd: model.addImplied, onRemove: model.removeImplied)
        }
        .disabled(model.saving)
    }

    @ViewBuilder private var speechActs: some View {
        let title = IntentWording.actsTitle(model.whose)
        ForEach(Array(model.draft.speechActs.indices), id: \.self) { i in
            Section {
                Picker("Act \(i + 1) type", selection: actBinding(i, \.type, default: .inform)) {
                    ForEach(SpeechAct.Kind.allCases, id: \.self) { kind in
                        Text(IntentWording.actLabel(kind, model.whose)).tag(kind)
                    }
                }
                TextField("Act \(i + 1) content", text: actBinding(i, \.content, default: ""), axis: .vertical)
                    .lineLimit(2...6)
                Toggle("Needs a reply", isOn: actBinding(i, \.needsReply, default: false))
                Button(role: .destructive) {
                    withAnimation { model.removeSpeechAct(at: i) }
                } label: {
                    Label("Remove", systemImage: "xmark.circle")
                }
                .accessibilityLabel("Remove act \(i + 1)")
            } header: {
                if i == 0 { Text(title) }
            }
        }
        Section {
            Button {
                withAnimation { model.addSpeechAct() }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .accessibilityLabel("Add to \(title.lowercased())")
        } header: {
            if model.draft.speechActs.isEmpty { Text(title) }
        }
    }

    /// A binding into one speech act that tolerates the row having just been removed.
    private func actBinding<V>(_ i: Int, _ key: WritableKeyPath<SpeechAct, V>, default value: V) -> Binding<V> {
        Binding(
            get: { model.draft.speechActs.indices.contains(i) ? model.draft.speechActs[i][keyPath: key] : value },
            set: { if model.draft.speechActs.indices.contains(i) { model.draft.speechActs[i][keyPath: key] = $0 } })
    }
}

/// An editable list of strings with remove buttons and "Add" (web `StringList`).
private struct StringListSection: View {
    var label: String
    var placeholder: String
    @Binding var items: [String]
    var onAdd: () -> Void
    var onRemove: (Int) -> Void

    var body: some View {
        Section(label) {
            ForEach(Array(items.indices), id: \.self) { i in
                HStack(alignment: .firstTextBaseline) {
                    TextField(placeholder, text: item(i), axis: .vertical)
                        .lineLimit(1...5)
                        .accessibilityLabel("\(label) \(i + 1)")
                    Button {
                        withAnimation { onRemove(i) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(label.lowercased()) \(i + 1)")
                }
            }
            Button {
                withAnimation { onAdd() }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .accessibilityLabel("Add to \(label.lowercased())")
        }
    }

    private func item(_ i: Int) -> Binding<String> {
        Binding(
            get: { items.indices.contains(i) ? items[i] : "" },
            set: { if items.indices.contains(i) { items[i] = $0 } })
    }
}

#Preview("Correct the reading (theirs)") {
    IntentEditorView(intent: PreviewData.thaiVoiceIntent, whose: .theirs, onCancel: {}, onSave: { _ in true })
}

#Preview("Edit what you mean (mine)") {
    IntentEditorView(intent: PreviewData.replyIntent, whose: .mine, onCancel: {}, onSave: { _ in true })
}

#Preview("Save failed, dark") {
    let model = IntentEditorModel(intent: PreviewData.replyIntent, whose: .mine)
    model.draft.gist = "You'll come at 8 instead."
    Task { await model.save { _ in false } }
    return IntentEditorView(model: model, onCancel: {}, onSave: { _ in false })
        .preferredColorScheme(.dark)
}

#Preview("Invalid, accessibility size") {
    let model = IntentEditorModel(intent: PreviewData.thaiVoiceIntent, whose: .theirs)
    model.draft.gist = "  "
    Task { await model.save { _ in true } }
    return IntentEditorView(model: model, onCancel: {}, onSave: { _ in true })
        .dynamicTypeSize(.accessibility2)
}
