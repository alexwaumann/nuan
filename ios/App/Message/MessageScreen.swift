import SwiftUI
import TranslateCore
import TranslateMedia
import TranslatePipeline
import TranslateStore
import TranslateUI

/// One message: progress, errors, the meaning, the reply versions with
/// their controls, the original recording, and "Reply to this".
struct MessageScreen: View {
    let messageId: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: MessageModel
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var controls = ReplyDefaults(tone: .auto, register: .casual, wantAudio: true)
    @State private var smart = false
    @State private var controlsInitialized = false

    init(messageId: String) {
        self.messageId = messageId
        _model = State(initialValue: MessageModel(messageId: messageId))
    }

    var body: some View {
        content
            .background(Palette.pageBackground)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.message != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                            .disabled(deleting)
                            .accessibilityIdentifier("message.delete")
                    }
                }
            }
            .confirmationDialog(deleteQuestion, isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await delete() } }
                Button("Keep", role: .cancel) {}
            }
            .sheet(isPresented: $editing) {
                if let m = model.message, let intent = m.intent, let env = app.env {
                    IntentEditorView(intent: intent, whose: IntentPerspective(direction: m.direction)) {
                        editing = false
                    } onSave: { patch in
                        let ok = model.saveIntent(env, patch)
                        if ok { editing = false }
                        return ok
                    }
                }
            }
            .task(id: messageId) {
                guard let env = app.env else { return }
                await model.observe(env)
            }
            .onChange(of: controlsKey, initial: true) { initializeControls() }
    }

    @ViewBuilder
    private var content: some View {
        if let m = model.message {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header(m).id("top")
                        sections(m)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .onChange(of: m.renders.count) { old, new in
                    if new > old, old > 0 { withAnimation { proxy.scrollTo("top", anchor: .top) } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if m.direction == .understand, m.intent != nil, !editing {
                    PrimaryButton(title: "Reply to this", systemImage: "arrowshape.turn.up.left") {
                        app.compose(ComposeRequest(direction: .reply, contactId: m.contactId, replyTo: m.id))
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("message.replyToThis")
                }
            }
        } else if model.missing {
            ContentUnavailableView("Message not found", systemImage: "questionmark.bubble")
        } else if let error = model.loadError {
            ErrorBanner(error).padding()
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("Opening message…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Header

    private var navigationTitle: String {
        guard let m = model.message else { return "" }
        return m.direction == .reply ? "Reply" : "Message"
    }

    private func header(_ m: Message) -> some View {
        let isReply = m.direction == .reply
        let contact = app.contact(m.contactId)
        let who = contact.map { "\(isReply ? "To" : "From") \($0.name)" } ?? (isReply ? "Your reply" : "Their message")
        return VStack(alignment: .leading, spacing: 4) {
            Eyebrow(
                isReply
                    ? "Reply · \(Format.languageName(m.sourceLang)) → \(Format.languageName(m.targetLang))"
                    : "From \(Format.languageName(m.sourceLang))")
            Text(who)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            TimelineView(.everyMinute) { context in
                Text(Format.relativeTime(m.createdAt, now: context.date))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Format.fullTime(m.createdAt))
            }
        }
        .accessibilityIdentifier("message.header")
    }

    // MARK: Body

    @ViewBuilder
    private func sections(_ m: Message) -> some View {
        let isReply = m.direction == .reply
        let latest = model.sortedRenders.first
        let readyError = m.status == .ready ? m.error : nil

        if model.working || m.status == .failed || (isReply && model.renderPending && latest == nil) {
            StageListView(message: m, renderPending: model.renderPending)
                .cardStyle()
                .accessibilityIdentifier("message.stages")
        }

        if m.status == .failed {
            ErrorBanner(
                m.error ?? "Something went wrong while processing this message.",
                retryLabel: model.isRetrying ? "Retrying…" : "Try again", busy: model.isRetrying
            ) {
                Task { if let env = app.env { await model.reunderstand(env, smart: false) } }
            }
            .accessibilityIdentifier("message.error")
        }
        if let readyError {
            if model.snapshot?.renderPending == true {
                // The server could not be reached; the render and its job are kept for Try again.
                ErrorBanner(readyError, retryLabel: model.isRetrying ? "Retrying…" : "Try again", busy: model.isRetrying) {
                    Task { if let env = app.env { await model.retryRender(env) } }
                }
                .accessibilityIdentifier("message.readyError")
            } else {
                ErrorBanner(readyError).accessibilityIdentifier("message.readyError")
            }
        }
        if let actionError = model.actionError {
            ErrorBanner(actionError).accessibilityIdentifier("message.actionError")
        }

        if let text = m.inputText, !text.isEmpty, m.intent == nil {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(isReply ? "What you wrote" : "Their message")
                Text(text)
                    .typesettingLanguage(Locale.Language(identifier: m.sourceLang))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .cardStyle()
        }

        if isReply, let latest {
            RenderCardView(render: latest, latest: true, media: model.media[latest.id] ?? .none)
                .id(latest.id)
                .accessibilityIdentifier("message.latestRender")
        }

        if latest != nil { renderControls(m, latest: latest) }
        if let card = IntentCardView(
            message: m, rereading: model.isRereading,
            onEdit: { editing = true },
            onReread: { Task { if let env = app.env { await model.reunderstand(env, smart: true) } } })
        {
            card.accessibilityIdentifier("message.intent")
        }
        if latest == nil { renderControls(m, latest: nil) }

        sourceAudio(m)

        let others = isReply ? Array(model.sortedRenders.dropFirst()) : model.sortedRenders
        if !others.isEmpty {
            Eyebrow(isReply ? "Earlier versions" : "Versions, newest first")
                .padding(.top, 8)
            ForEach(Array(others.enumerated()), id: \.element.id) { i, r in
                RenderCardView(render: r, latest: !isReply && i == 0, media: model.media[r.id] ?? .none)
            }
        }
    }

    @ViewBuilder
    private func renderControls(_ m: Message, latest: Render?) -> some View {
        if m.direction == .reply, m.intent != nil {
            let busy = model.renderPending
            VStack(alignment: .leading, spacing: 14) {
                Eyebrow(latest != nil ? "Try another version" : "Write the reply")
                if model.intentChanged, latest != nil {
                    Label("You changed the meaning — regenerate to update the wording.", systemImage: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ReplyControlsView(values: $controls, disabled: busy)
                HintToggle("Stronger model", hint: "Slower, more careful", isOn: $smart)
                    .disabled(busy)
                PrimaryButton(
                    title: busy
                        ? "Writing… (a few seconds)"
                        : latest != nil ? "Regenerate" : "Write it in \(Format.languageName(m.targetLang))",
                    systemImage: "arrow.clockwise", busy: busy
                ) {
                    Task { if let env = app.env { await model.requestRender(env, values: controls, smart: smart) } }
                }
                .disabled(busy || model.working)
                .accessibilityIdentifier("message.render")
            }
            .cardStyle()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Make a version")
        }
    }

    @ViewBuilder
    private func sourceAudio(_ m: Message) -> some View {
        if m.audioMediaId != nil {
            let isReply = m.direction == .reply
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow(isReply ? "Your recording" : "Original voice message")
                switch model.source {
                case .file(let url):
                    AudioPlayerView(url: url, title: isReply ? "Your recording" : "Original voice message").id(url)
                case .unplayable:
                    Label(MediaMessages.playbackUnavailable, systemImage: "speaker.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                case .gone, .none:
                    Label(AudioPlayerModel.missingMessage, systemImage: "speaker.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .cardStyle()
            .accessibilityIdentifier("message.sourceAudio")
        }
    }

    // MARK: Controls defaults

    private struct ControlsKey: Equatable {
        var hasMessage: Bool
        var contactKnown: Bool
    }

    private var controlsKey: ControlsKey {
        let m = model.message
        return ControlsKey(hasMessage: m != nil, contactKnown: m?.contactId == nil || app.contact(m?.contactId) != nil)
    }

    /// Once the message (and its person) is known, start the render controls from the person's
    /// defaults, else the settings; tone starts on "auto".
    private func initializeControls() {
        guard !controlsInitialized, let m = model.message else { return }
        controls = ReplyDefaults(contact: app.contact(m.contactId), settings: app.settings)
        controlsInitialized = true
    }

    // MARK: Delete

    private var deleteQuestion: String {
        guard let m = model.message else { return "Delete this message?" }
        let hasAudio = m.audioMediaId != nil || m.renders.contains { $0.audioMediaId != nil }
        return hasAudio ? "Delete this message and its audio?" : "Delete this message?"
    }

    private func delete() async {
        guard let env = app.env else { return }
        deleting = true
        if await model.delete(env) {
            dismiss()
        }
        deleting = false
    }
}
