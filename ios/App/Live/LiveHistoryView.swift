import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// One earlier conversation: every turn with what was heard, what it was turned into, and the
/// recording while it is kept.
struct LiveConversationScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationId: String

    @State private var conversation: LiveConversation?
    @State private var turns: [LiveTurn] = []
    @State private var confirmDelete = false
    @State private var error: String?

    private var name: String { conversation?.person.name ?? "Someone new" }

    var body: some View {
        List {
            if let error {
                Section { ErrorBanner(error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            if let conversation {
                Section {
                    LabeledContent("With", value: name)
                    LabeledContent("Started", value: Format.fullTime(conversation.createdAt))
                    LabeledContent(
                        "Languages",
                        value: "\(Format.languageName(conversation.ownerLang)) ↔ \(Format.languageName(conversation.otherLang))")
                }
            }
            Section {
                ForEach(turns) { turn in
                    LiveTurnRow(turn: turn, speakerName: turn.speaker == .owner ? "You" : name)
                }
            } footer: {
                Text("Kept on this iPhone only. Recordings follow Settings > Storage.")
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .destructiveAction) {
                Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .accessibilityIdentifier("live.conversation.delete")
            }
        }
        .confirmationDialog("Delete this conversation?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { remove() }
            Button("Keep", role: .cancel) {}
        }
        .task {
            guard let env = app.env else { return }
            conversation = try? env.database.live.conversation(conversationId)
            do {
                for try await t in env.database.observeLiveTurns(conversationId) { turns = t }
            } catch {}
        }
    }

    private func remove() {
        guard let env = app.env else { return }
        do {
            try env.liveStore.delete(conversationId)
            dismiss()
        } catch {
            self.error = userMessage(error)
        }
    }
}

struct LiveTurnRow: View {
    @Environment(AppModel.self) private var app
    let turn: LiveTurn
    let speakerName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(speakerName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(turn.speaker == .owner ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                Spacer()
                Text(Format.relativeTime(turn.createdAt))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(turn.transcript)
                .typesettingLanguage(Locale.Language(identifier: turn.sourceLang))
                .textSelection(.enabled)
            Text(turn.translation)
                .foregroundStyle(.secondary)
                .typesettingLanguage(Locale.Language(identifier: turn.targetLang))
                .textSelection(.enabled)
            if let id = turn.audioMediaId, let file = try? app.env?.media.resolve(id) {
                AudioPlayerView(url: file.url, title: "Recording of this turn")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}
