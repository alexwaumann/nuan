import SwiftUI
import TranslateCore
import TranslateMedia
import TranslateStore
import TranslateUI

/// The share sheet: controls, then the stage list, then the result, all inside the sheet.
struct ShareRootView: View {
    @Bindable var model: ShareModel
    var onClose: () -> Void
    /// "Reply in Nuan": continue in the app with a reply to the understood message.
    var onReplyInApp: () -> Void

    var body: some View {
        NavigationStack {
            content
                .background(Palette.pageBackground)
                .navigationTitle("Nuan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { closeButton }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Opening")
        case .blocked(let blocker):
            BlockedView(blocker: blocker)
        case .compose, .creating:
            ComposeView(model: model)
        case .message:
            if let snapshot = model.snapshot {
                MessageResultView(model: model, snapshot: snapshot, onReplyInApp: onReplyInApp)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ToolbarContentBuilder private var closeButton: some ToolbarContent {
        switch model.phase {
        case .blocked:
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", action: onClose)
            }
        case .loading, .compose:
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onClose)
            }
        case .creating, .message:
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onClose)
                    .accessibilityIdentifier("share.done")
            }
        }
    }
}

// MARK: - Blocked

private struct BlockedView: View {
    var blocker: ShareModel.Blocker

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(blocker.text)
                .accessibilityIdentifier("share.blocked")
        }
    }

    private var title: String {
        switch blocker {
        case .notSetUp: "Open Nuan first"
        case .setup: "Can't open Nuan"
        case .unreadable, .media: "Can't translate this"
        }
    }

    private var icon: String {
        switch blocker {
        case .notSetUp: "hand.wave"
        case .setup: "externaldrive.badge.exclamationmark"
        case .unreadable, .media: "exclamationmark.triangle"
        }
    }
}

// MARK: - Compose

private struct ComposeView: View {
    @Bindable var model: ShareModel

    private var creating: Bool { model.phase == .creating }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("What do you want to do?", selection: $model.direction) {
                    Text("Understand").tag(Direction.understand)
                    Text("Reply").tag(Direction.reply)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("share.direction")

                if let item = model.item {
                    SharedItemCard(item: item, probe: model.probe, isReply: model.isReply)
                }

                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledField(model.isReply ? "To" : "From") {
                            ContactMenu(model.isReply ? "To" : "From", contacts: model.contacts, selection: $model.contactId)
                        }
                        Text("\(Format.languageName(model.languages.source)) → \(Format.languageName(model.languages.target))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if model.isReply {
                        ReplyControlsView(values: $model.reply)
                    }
                }
                .cardStyle()

                if let error = model.createError {
                    ErrorBanner(error) { model.start() }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .disabled(creating)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Button {
                model.start()
            } label: {
                HStack(spacing: 8) {
                    if creating { ProgressView() }
                    Text(creating ? "Starting…" : model.primaryTitle)
                }
                .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!model.canStart)
            .padding(.horizontal)
            .padding(.bottom, 8)
            .accessibilityIdentifier("share.start")
        }
    }
}

/// What was shared: the text, or a file row (no video preview; audio can be played).
private struct SharedItemCard: View {
    var item: SharedItem
    var probe: MediaProbeResult?
    var isReply: Bool

    var body: some View {
        switch item {
        case .text(let text):
            VStack(alignment: .leading, spacing: 6) {
                Text(isReply ? "What you want to say" : "Their message")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(text)
                    .lineLimit(8)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cardStyle()
        case .media(let file):
            let isVideo = probe?.hasVideo ?? file.looksLikeVideo
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: isVideo ? "video" : "waveform")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.displayName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(details(file, isVideo: isVideo))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                if !isVideo {
                    if case .passthrough? = probe?.route {
                        Label(MediaMessages.playbackUnavailable, systemImage: "speaker.slash")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        AudioPlayerView(url: file.url, title: "Shared audio")
                    }
                }
            }
            .cardStyle()
        }
    }

    private func details(_ file: SharedFile, isVideo: Bool) -> String {
        var parts = [isVideo ? "Video" : "Audio"]
        if let d = probe?.durationSeconds { parts.append(UIFormat.clock(d)) }
        if file.byteCount > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: file.byteCount, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Result

private struct MessageResultView: View {
    @Bindable var model: ShareModel
    var snapshot: MessageSnapshot
    var onReplyInApp: () -> Void

    private var m: Message { snapshot.message }
    private var isReply: Bool { m.direction == .reply }
    private var working: Bool { m.status != .ready && m.status != .failed }
    private var readyError: String? { m.status == .ready ? m.error : nil }
    private var renderPending: Bool { snapshot.renderPending && readyError == nil }
    private var latest: Render? { ShareModel.latestRender(m) }
    /// Offline: the job stopped and the message waits for the app.
    private var waitingForApp: Bool { model.deferred && (working || snapshot.renderPending) }
    private var contact: Contact? { model.contacts.first { $0.id == m.contactId } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if waitingForApp {
                    ErrorBanner(ShareWording.offline, retryLabel: model.actionBusy ? "Retrying…" : "Try again", busy: model.actionBusy) {
                        model.retryOffline()
                    }
                    .accessibilityIdentifier("share.offline")
                } else if working || m.status == .failed || (isReply && renderPending && latest == nil) {
                    StageListView(message: m, renderPending: renderPending)
                        .cardStyle()
                        .accessibilityIdentifier("share.stages")
                }
                if m.status == .failed {
                    let text = ShareModel.displayError(m.error ?? "Something went wrong while processing this message.")
                    if ShareModel.isRetryable(m.error ?? "") {
                        ErrorBanner(text, retryLabel: model.actionBusy ? "Retrying…" : "Try again", busy: model.actionBusy) {
                            model.retryUnderstanding()
                        }
                    } else {
                        ErrorBanner(text)
                    }
                }
                if let readyError {
                    ErrorBanner(ShareModel.displayError(readyError))
                }
                if let error = model.actionError {
                    ErrorBanner(error)
                }
                if let text = m.inputText, m.intent == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(isReply ? "What you wrote" : "Their message")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .cardStyle()
                }
                if isReply, let latest {
                    RenderCardView(render: latest, latest: true, media: model.renderMedia)
                        .id(latest.id)
                }
                if isReply, m.intent != nil, latest == nil, !renderPending, !working {
                    writeReplyCard
                }
                if let card = IntentCardView(message: m) {
                    card
                }
                if !working && !waitingForApp {
                    Label(ShareWording.saved, systemImage: "clock.arrow.circlepath")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("share.saved")
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .animation(.default, value: m.status)
        }
        .safeAreaInset(edge: .bottom) {
            if !isReply, m.intent != nil, !working {
                VStack(spacing: 8) {
                    if model.appDidNotOpen {
                        Text(ShareWording.openAppYourself)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("share.openAppYourself")
                    }
                    Button(action: onReplyInApp) {
                        Label("Reply in Nuan", systemImage: "arrowshape.turn.up.left")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("share.replyInApp")
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(
                isReply
                    ? "Reply · \(Format.languageName(m.sourceLang)) → \(Format.languageName(m.targetLang))"
                    : "From \(Format.languageName(m.sourceLang))"
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var title: String {
        if let contact { return "\(isReply ? "To" : "From") \(contact.name)" }
        return isReply ? "Your reply" : "Their message"
    }

    /// The reply was not written automatically (it failed, or the settings ask to confirm the
    /// meaning first): the controls and the button to write it.
    private var writeReplyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Write the reply")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            ReplyControlsView(values: $model.reply, disabled: model.actionBusy)
            Button {
                model.writeReply()
            } label: {
                HStack(spacing: 8) {
                    if model.actionBusy { ProgressView() }
                    Text(model.actionBusy ? "Writing…" : "Write it in \(Format.languageName(m.targetLang))")
                }
                .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(model.actionBusy)
        }
        .cardStyle()
    }
}
