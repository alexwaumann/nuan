import AVKit
import PhotosUI
import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI
import UniformTypeIdentifiers

/// The New tab: Understand / Reply, the person, text or a recording or a file,
/// the reply controls, and the button that creates the message and opens it.
struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    @State private var direction: Direction = .understand
    @State private var contactId: String?
    /// Once the person is set by hand (or by "Reply to this"), the last-used default must not override it.
    @State private var contactChosen = false
    @State private var text = ""
    @State private var attachment: Attachment?
    @State private var replyDefaults = ReplyDefaults(tone: .auto, register: Settings.defaults.defaultRegister, wantAudio: true)
    @State private var replyTo: Message?
    @State private var fileError: String?
    @State private var loadingFile = false
    @State private var submitting = false
    @State private var submitError: String?
    @State private var recorder: RecorderAdapter?
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var dropTargeted = false
    @FocusState private var textFocused: Bool

    private var isReply: Bool { direction == .reply }
    private var contact: Contact? { model.contact(contactId) }
    private var langs: (sourceLang: String, targetLang: String) {
        Defaults.langs(direction: direction, settings: model.settings, contactLang: contact?.lang)
    }
    private var canSubmit: Bool {
        !submitting && !loadingFile && (attachment != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("What do you want to do?", selection: $direction) {
                    Text("Understand").tag(Direction.understand)
                    Text("Reply").tag(Direction.reply)
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .accessibilityIdentifier("compose.direction")

                if isReply, let replyTo {
                    replyQuote(replyTo)
                }

                VStack(alignment: .leading, spacing: 18) {
                    personField
                    if let attachment {
                        attachmentView(attachment)
                    } else {
                        inputFields
                    }
                    if isReply {
                        ReplyControlsView(values: $replyDefaults, disabled: submitting)
                            .accessibilityIdentifier("compose.replyControls")
                    }
                }
                .cardStyle()

                talkInPerson
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.pageBackground)
        .navigationTitle("New")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { textFocused = false }
                    .accessibilityIdentifier("compose.keyboardDone")
            }
        }
        .safeAreaInset(edge: .bottom) { actionDock }
        .overlay {
            if dropTargeted {
                Text("Drop the file to attach it")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.tint.opacity(0.15))
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: ReceivedMediaFile.self) { files, _ in
            guard let file = files.first else { return false }
            Task { await attachFile(file.url, name: file.originalName, move: true) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .videos, photoLibrary: .shared())
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task { await loadPhoto(item) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.audio, .movie, .audiovisualContent]) { result in
            switch result {
            case .success(let url): Task { await importFromFiles(url) }
            case .failure(let error): fileError = error.localizedDescription
            }
        }
        .task {
            if recorder == nil, let env = model.env { recorder = RecorderAdapter(directory: env.paths.tmp) }
            applyLastUsedPerson()
            applyReplyDefaults()
        }
        .onChange(of: model.composeRequest) { _, request in
            if let request { apply(request) }
        }
        .onAppear {
            if let request = model.composeRequest { apply(request) }
        }
        .onChange(of: replyDefaultsKey) { applyReplyDefaults() }
    }

    // MARK: Sections

    /// The way into a live, face-to-face conversation.
    private var talkInPerson: some View {
        NavigationLink(value: Route.live(contactId: contactId)) {
            HStack(spacing: 12) {
                Image(systemName: "person.2.wave.2.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 40, height: 40)
                    .background(.tint.opacity(0.12), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Talk in person")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    HintText("Put the phone between you and take turns speaking.")
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .cardStyle()
        .accessibilityIdentifier("compose.live")
    }

    private func replyQuote(_ m: Message) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow("Replying to")
            Text(Format.messageSummary(m))
                .lineLimit(2)
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.insetFill, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule().fill(.tint).frame(width: 3).padding(.vertical, 8)
        }
        .accessibilityElement(children: .combine)
    }

    private var personField: some View {
        VStack(alignment: .leading, spacing: 6) {
            PersonMenu(
                title: isReply ? "To" : "From", contacts: model.contacts,
                selection: Binding(get: { contactId }, set: { contactId = $0; contactChosen = true }),
                identifier: "compose.contact")
            HintText("\(Format.languageName(langs.sourceLang)) → \(Format.languageName(langs.targetLang))")
                .accessibilityLabel("From \(Format.languageName(langs.sourceLang)) to \(Format.languageName(langs.targetLang))")
        }
    }

    @ViewBuilder
    private var inputFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isReply ? "What do you want to say?" : "Their message")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(
                isReply
                    ? "Type it the way you'd say it in \(Format.languageName(langs.sourceLang))…"
                    : "Paste their text, or attach the voice message below",
                text: $text, axis: .vertical
            )
            .lineLimit(3...12)
            .typesettingLanguage(Locale.Language(identifier: langs.sourceLang))
            .focused($textFocused)
            .padding(12)
            .background(Palette.insetFill, in: .rect(cornerRadius: 12, style: .continuous))
            .accessibilityLabel(isReply ? "What do you want to say?" : "Their message")
            .accessibilityIdentifier("compose.text")
        }

        if let recorder {
            RecorderView(recorder: recorder, disabled: submitting || loadingFile) { url, seconds in
                Task { await attachFile(url, name: url.lastPathComponent, source: .recorded, seconds: seconds, move: true) }
            }
            .accessibilityIdentifier("compose.recorder")
            if recorder.permissionDenied {
                Button("Open Settings", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("compose.openSettings")
            }
        }

        Menu {
            Button("Video from Photos", systemImage: "photo.on.rectangle") { showPhotos = true }
                .accessibilityIdentifier("compose.attach.photos")
            Button("Audio or video from Files", systemImage: "folder") { showFiles = true }
                .accessibilityIdentifier("compose.attach.files")
        } label: {
            Label(loadingFile ? "Attaching…" : "Attach file", systemImage: "paperclip")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(submitting || loadingFile)
        .accessibilityIdentifier("compose.attach")

        if !isReply {
            HintText("Screen recordings of a voice message work too.")
        }
        if let fileError {
            Text(fileError)
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier("compose.fileError")
        }
    }

    private func attachmentView(_ a: Attachment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: a.kind == .video ? "video.fill" : "waveform")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 40, height: 40)
                    .background(.tint.opacity(0.12), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.title).lineLimit(1).truncationMode(.middle)
                    HintText(a.detail)
                }
                Spacer(minLength: 0)
                Button {
                    removeAttachment()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .disabled(submitting)
                .accessibilityLabel("Remove attachment")
                .accessibilityIdentifier("compose.removeAttachment")
            }
            .accessibilityElement(children: .contain)
            switch a.kind {
            case .audio:
                AudioPlayerView(url: a.url, title: a.title).id(a.url)
            case .video:
                VideoPlayer(player: AVPlayer(url: a.url))
                    .frame(height: 220)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    .id(a.url)
            }
        }
        .accessibilityIdentifier("compose.attachment")
    }

    private var actionDock: some View {
        VStack(spacing: 10) {
            if let submitError {
                ErrorBanner(submitError, onRetry: { Task { await submit() } })
            }
            PrimaryButton(
                title: submitting
                    ? "Sending…" : isReply ? "Write it in \(Format.languageName(langs.targetLang))" : "What did they mean?",
                busy: submitting
            ) {
                Task { await submit() }
            }
            .disabled(!canSubmit)
            .accessibilityIdentifier("compose.submit")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Defaults

    private struct DefaultsKey: Equatable {
        var contactId: String?
        var contactRegister: Register?
        var contactAudio: Bool?
        var settingsRegister: Register
        var settingsAudio: Bool
    }

    private var replyDefaultsKey: DefaultsKey {
        DefaultsKey(
            contactId: contact?.id, contactRegister: contact?.defaultRegister, contactAudio: contact?.defaultWantAudio,
            settingsRegister: model.settings.defaultRegister, settingsAudio: model.settings.defaultWantAudio)
    }

    /// The person's defaults (else the settings) for formality and the voice version; tone stays
    /// as picked (it is per message).
    private func applyReplyDefaults() {
        let d = ReplyDefaults(contact: contact, settings: model.settings)
        replyDefaults.register = d.register
        replyDefaults.wantAudio = d.wantAudio
    }

    /// Default to whoever the most recent message was with.
    private func applyLastUsedPerson() {
        guard !contactChosen, contactId == nil, let env = model.env else { return }
        if let last = try? env.database.contacts.lastUsedId() { contactId = last }
    }

    private func apply(_ request: ComposeRequest) {
        model.composeRequest = nil
        direction = request.direction
        if request.contactId != nil || request.replyTo != nil {
            contactId = request.contactId
            contactChosen = true
        }
        replyTo = request.replyTo.flatMap { try? model.env?.database.messages.get($0) }
        submitError = nil
        textFocused = request.direction == .reply && attachment == nil
    }

    // MARK: Files

    private func attachFile(_ url: URL, name: String, source: Attachment.Source = .picked, seconds: Double? = nil, move: Bool) async {
        guard let env = model.env else { return }
        fileError = nil
        loadingFile = true
        defer { loadingFile = false }
        do {
            let a = try await Attachment.make(
                from: url, name: name, source: source, seconds: seconds, into: env.paths.tmp, move: move)
            removeAttachment()
            attachment = a
            textFocused = false
        } catch {
            if move { try? FileManager.default.removeItem(at: url) }
            fileError = (error as? AttachmentError)?.message ?? error.localizedDescription
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        loadingFile = true
        do {
            guard let file = try await item.loadTransferable(type: ReceivedMediaFile.self) else {
                loadingFile = false
                fileError = Attachment.notMediaMessage
                return
            }
            await attachFile(file.url, name: file.originalName, move: true)
        } catch {
            loadingFile = false
            fileError = error.localizedDescription
        }
    }

    private func importFromFiles(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        await attachFile(url, name: url.lastPathComponent, move: false)
    }

    private func removeAttachment() {
        if let attachment { try? FileManager.default.removeItem(at: attachment.url) }
        attachment = nil
    }

    // MARK: Submit

    private func submit() async {
        guard canSubmit, let env = model.env else { return }
        submitting = true
        submitError = nil
        textFocused = false
        let l = langs
        var input = CreateMessageInput(
            direction: direction, sourceLang: l.sourceLang, targetLang: l.targetLang, contactId: contactId)
        if attachment == nil { input.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if isReply {
            input.tone = replyDefaults.tone
            input.register = replyDefaults.register
            input.wantAudio = replyDefaults.wantAudio
        }
        do {
            let created = try await env.pipeline.createMessage(input, file: attachment?.url)
            removeAttachment()
            text = ""
            replyTo = nil
            replyDefaults.tone = .auto
            submitting = false
            model.newPath.append(.message(created.id))
        } catch {
            submitError = userMessage(error)
            submitting = false
        }
    }
}
