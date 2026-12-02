import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// History pages, 30 at a time, newest first, by the `(createdAt, id)` cursor. Every page shown
/// is fetched again (by the same cursors) after any database change, so rows stay live.
@MainActor
@Observable
final class HistoryModel {
    static let pageSize = 30

    private(set) var items: [Message] = []
    private(set) var loaded = false
    private(set) var loadError: String?
    private(set) var loadingMore = false
    /// No older messages.
    private(set) var done = false
    private var pages = 1
    private(set) var contactId: String?

    func setFilter(_ contactId: String?, env: AppEnvironment) {
        guard contactId != self.contactId || !loaded else { return }
        self.contactId = contactId
        pages = 1
        done = false
        reload(env)
    }

    /// Re-reads every loaded page.
    func reload(_ env: AppEnvironment) {
        do {
            var all: [Message] = []
            var cursor: MessageCursor?
            var lastCount = 0
            for _ in 0..<pages {
                let page = try env.database.messages.list(contactId: contactId, limit: Self.pageSize, before: cursor)
                all += page
                lastCount = page.count
                guard let last = page.last, page.count == Self.pageSize else { break }
                cursor = MessageCursor(last)
            }
            items = all
            done = lastCount < Self.pageSize
            loadError = nil
        } catch {
            loadError = userMessage(error)
        }
        loaded = true
    }

    /// "Show older": the next page after the last row's cursor.
    func loadMore(_ env: AppEnvironment) {
        guard let last = items.last, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try env.database.messages.list(contactId: contactId, limit: Self.pageSize, before: MessageCursor(last))
            let seen = Set(items.map(\.id))
            let fresh = page.filter { !seen.contains($0.id) }
            items += fresh
            pages += 1
            done = page.count < Self.pageSize || fresh.isEmpty
        } catch {
            loadError = userMessage(error)
        }
    }

    /// Reloads now (the view may have been off screen) and after every change.
    func watch(_ env: AppEnvironment) async {
        let changes = env.database.changes()
        if loaded { reload(env) }
        for await _ in changes {
            reload(env)
        }
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var model = HistoryModel()
    @State private var confirming: Message?
    @State private var deleteError: String?

    var body: some View {
        @Bindable var app = app
        List {
            if !app.contacts.isEmpty {
                Section {
                    ContactMenu("Show", contacts: app.contacts, selection: $app.historyFilter, emptyLabel: "Everyone")
                        .accessibilityIdentifier("history.filter")
                }
            }
            if let error = model.loadError ?? deleteError {
                Section { ErrorBanner(error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            if !model.items.isEmpty {
                Section {
                    ForEach(model.items) { m in
                        NavigationLink(value: Route.message(m.id)) {
                            HistoryRow(message: m, contactName: app.contact(m.contactId)?.name, ownerLang: app.settings.ownerLang)
                        }
                        .accessibilityIdentifier("history.row")
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", systemImage: "trash", role: .destructive) { confirming = m }
                                .tint(.red)
                        }
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { confirming = m }
                        }
                    }
                    if !model.done, model.items.count >= HistoryModel.pageSize {
                        Button {
                            if let env = app.env { model.loadMore(env) }
                        } label: {
                            Text(model.loadingMore ? "Loading…" : "Show older")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(model.loadingMore)
                        .accessibilityIdentifier("history.showOlder")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if model.loaded, model.items.isEmpty, model.loadError == nil {
                ContentUnavailableView {
                    Label(
                        app.historyFilter != nil ? "Nothing with this person yet" : "No messages yet",
                        systemImage: "clock")
                } description: {
                    Text("Messages you understand or reply to will be kept here.")
                } actions: {
                    Button("Start one") { app.compose(ComposeRequest(direction: .understand)) }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("history.startOne")
                }
            }
        }
        .navigationTitle("History")
        .confirmationDialog(
            deleteQuestion, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible, presenting: confirming
        ) { m in
            Button("Delete", role: .destructive) { Task { await delete(m) } }
            Button("Keep", role: .cancel) {}
        }
        .task(id: app.historyFilter) {
            guard let env = app.env else { return }
            model.setFilter(app.historyFilter, env: env)
        }
        .task {
            guard let env = app.env else { return }
            if !model.loaded { model.setFilter(app.historyFilter, env: env) }
            await model.watch(env)
        }
    }

    private var deleteQuestion: String {
        guard let m = confirming else { return "Delete this message?" }
        let hasAudio = m.audioMediaId != nil || m.renders.contains { $0.audioMediaId != nil }
        return hasAudio ? "Delete this message and its audio?" : "Delete this message?"
    }

    private func delete(_ m: Message) async {
        guard let env = app.env else { return }
        deleteError = nil
        do {
            try await env.pipeline.deleteMessage(m.id)
            model.remove(m.id)
        } catch {
            deleteError = userMessage(error)
        }
        confirming = nil
    }
}

/// One History row: direction badge, who, when, the summary and a non-ready status.
struct HistoryRow: View {
    let message: Message
    let contactName: String?
    /// The language gists are written in.
    let ownerLang: String

    var body: some View {
        let m = message
        let isReply = m.direction == .reply
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isReply ? "arrowshape.turn.up.left.fill" : m.inputKind == .text ? "text.bubble.fill" : "waveform")
                .font(.subheadline)
                .foregroundStyle(isReply ? Color.white : Color.accentColor)
                .frame(width: 32, height: 32)
                .background(isReply ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.accentColor.opacity(0.14)), in: .circle)
                .accessibilityLabel(isReply ? "Your reply" : "Their message")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(who)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    TimelineView(.everyMinute) { context in
                        Text(Format.relativeTime(m.createdAt, now: context.date))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(Format.messageSummary(m))
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                    .typesettingLanguage(Locale.Language(identifier: summaryLanguage))
                if m.status != .ready {
                    StatusTag(status: m.status)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var who: String {
        let m = message
        if m.direction == .reply { return contactName.map { "To \($0)" } ?? "Reply" }
        return contactName.map { "From \($0)" } ?? "Message"
    }

    /// The gist is in the owner's language; otherwise the sent text or the typed input.
    private var summaryLanguage: String {
        let m = message
        if let gist = m.intent?.gist, !gist.isEmpty { return ownerLang }
        if m.direction == .reply, !m.renders.isEmpty { return m.targetLang }
        return m.inputText != nil ? m.sourceLang : ownerLang
    }
}

struct StatusTag: View {
    let status: MessageStatus

    var body: some View {
        Text(status.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .foregroundStyle(status == .failed ? Color.red : Color.secondary)
            .background((status == .failed ? Color.red : Color.secondary).opacity(0.14), in: .capsule)
    }
}
