import CoreTransferable
import SwiftUI
import TranslateCore
#if canImport(UIKit)
import UIKit
#endif
import UniformTypeIdentifiers

// MARK: - Media and sharing

/// Local files for a render's audio, supplied by the caller (the store resolves media ids to paths).
public struct RenderMedia: Sendable {
    /// The voice version (.m4a); nil when there is none or the file is gone.
    public var audioURL: URL?
    /// The video card (.mp4) when it exists on disk.
    public var videoCardURL: URL?
    /// Builds the video card when it is missing (cards are not backed up and are rebuilt from the
    /// audio). Runs when a share target asks for the file.
    public var makeVideoCard: (@Sendable () async throws -> URL)?

    public init(audioURL: URL? = nil, videoCardURL: URL? = nil, makeVideoCard: (@Sendable () async throws -> URL)? = nil) {
        self.audioURL = audioURL
        self.videoCardURL = videoCardURL
        self.makeVideoCard = makeVideoCard
    }

    public static let none = RenderMedia()

    /// A shareable video card: the existing file, else one built on demand.
    var videoCardSource: (@Sendable () async throws -> URL)? {
        if let videoCardURL { return { videoCardURL } }
        return makeVideoCard
    }
}

/// A media file to hand to `ShareLink`. The file is resolved (and built, for a missing card) only
/// when a share target asks for it, then shared under a readable name ("reply-warm-8f2c1a.m4a").
public struct ShareableMediaFile: Transferable, Sendable {
    public enum Kind: String, Sendable, Hashable {
        case audio, videoCard
    }

    public let kind: Kind
    public let fileName: String
    private let resolve: @Sendable () async throws -> URL

    public init(kind: Kind, fileName: String, resolve: @escaping @Sendable () async throws -> URL) {
        self.kind = kind
        self.fileName = fileName
        self.resolve = resolve
    }

    public init(kind: Kind, fileName: String, url: URL) {
        self.init(kind: kind, fileName: fileName) { url }
    }

    public var contentType: UTType { kind == .audio ? .mpeg4Audio : .mpeg4Movie }

    /// Resolves the source and stages it under `fileName` for sharing.
    public func stagedFile() async throws -> URL {
        try RenderShare.stage(try await resolve(), as: fileName)
    }

    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Audio) { item in
            SentTransferredFile(try await item.stagedFile(), allowAccessingOriginalFile: true)
        }
        .exportingCondition { $0.kind == .audio }
        .suggestedFileName { $0.fileName }
        FileRepresentation(exportedContentType: .mpeg4Movie) { item in
            SentTransferredFile(try await item.stagedFile(), allowAccessingOriginalFile: true)
        }
        .exportingCondition { $0.kind == .videoCard }
        .suggestedFileName { $0.fileName }
    }
}

/// Share items and file names for a render (web RenderCard `ShareButton`).
public enum RenderShare {
    /// "reply-warm-8f2c1a": tone and the first six characters of the render id.
    public static func baseName(_ render: Render) -> String {
        "reply-\(render.tone.rawValue)-\(String(render.id.prefix(6)))"
    }

    public static func audioFileName(_ render: Render) -> String { "\(baseName(render)).m4a" }
    public static func videoCardFileName(_ render: Render) -> String { "\(baseName(render))-card.mp4" }

    /// The audio share item, when there is an audio file.
    public static func audioItem(_ render: Render, media: RenderMedia) -> ShareableMediaFile? {
        guard render.audioMediaId != nil, let url = media.audioURL else { return nil }
        return ShareableMediaFile(kind: .audio, fileName: audioFileName(render), url: url)
    }

    /// The video card share item, when there is a card or one can be built.
    public static func videoCardItem(_ render: Render, media: RenderMedia) -> ShareableMediaFile? {
        guard let source = media.videoCardSource else { return nil }
        return ShareableMediaFile(kind: .videoCard, fileName: videoCardFileName(render), resolve: source)
    }

    /// Where staged copies go (temporary; the system clears it).
    public static var stagingDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: "Share", directoryHint: .isDirectory)
    }

    /// A hard link (or copy) of `source` named `name` in a fresh folder under `directory`, so the
    /// receiving app sees a readable file name. Returns `source` itself when it already has that name.
    public static func stage(_ source: URL, as name: String, in directory: URL = stagingDirectory) throws -> URL {
        if source.lastPathComponent == name { return source }
        let fm = FileManager.default
        let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: name)
        do {
            try fm.linkItem(at: source, to: target)
        } catch {
            try fm.copyItem(at: source, to: target)
        }
        return target
    }
}

// MARK: - Card

/// One version of a reply (web RenderCard.tsx): the text to send with Copy and Share, romanization,
/// back-translation, drift notes, audio with sharing, alternates and the reasons for the wording.
public struct RenderCardView: View {
    private let render: Render
    private let latest: Bool
    private let media: RenderMedia
    private let onCopy: ((String) -> Void)?

    /// - Parameters:
    ///   - latest: Highlights the newest version.
    ///   - media: Local audio and video card files.
    ///   - onCopy: Called with the copied text (main text or an alternate).
    public init(render: Render, latest: Bool = false, media: RenderMedia = .none, onCopy: ((String) -> Void)? = nil) {
        self.render = render
        self.latest = latest
        self.media = media
        self.onCopy = onCopy
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            VStack(alignment: .leading, spacing: 8) {
                Text(render.text)
                    .font(.title2.weight(.medium))
                    .lineSpacing(6)
                    .messageLanguage(render.targetLang)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let roman = render.romanization, !roman.isEmpty {
                    Text(roman)
                        .italic()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            primaryActions
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(RenderWording.backTranslationTitle(targetLang: render.targetLang))
                Text(RenderWording.quoted(render.backTranslation))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !render.driftNotes.isEmpty { driftBox }
            if RenderWording.showsAudioSection(render) { audioSection }
            if !render.alternates.isEmpty { alternates }
            if !render.choices.isEmpty {
                Divider()
                DisclosureGroup {
                    BulletList(items: render.choices)
                        .padding(.top, 8)
                } label: {
                    Text("Why it's worded this way").fontWeight(.semibold)
                }
            }
        }
        .cardStyle(highlighted: latest)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(RenderWording.accessibilityLabel(render))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            FlowLayout(spacing: 6) {
                Tag(text: RenderWording.toneSummary(render))
                Tag(text: render.register.label, quiet: true)
            }
            Spacer(minLength: 8)
            TimelineView(.everyMinute) { context in
                Text(Format.relativeTime(render.createdAt, now: context.date))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var primaryActions: some View {
        AdaptiveStack(spacing: 10) {
            CopyButton(render.text, label: "Copy text", prominence: .primary) { onCopy?(render.text) }
            ShareLink(item: render.text) {
                Label("Share text", systemImage: "square.and.arrow.up")
                    .frame(minHeight: 30)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
    }

    private var driftBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Check this", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            BulletList(items: render.driftNotes)
        }
        .foregroundStyle(Palette.warnInk)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.warnBackground, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.warnLine)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Where the meaning drifts")
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Audio")
            if render.audioMediaId != nil {
                if let url = media.audioURL {
                    AudioPlayerView(url: url, title: "Audio")
                        .id(url)
                    if let voice = render.audioVoice {
                        Text(RenderWording.voiceLine(voice))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("render.voice")
                    }
                } else {
                    Label(AudioPlayerModel.missingMessage, systemImage: "speaker.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = render.audioError {
                InlineWarning(text: RenderWording.audioError(error))
            }
            let audio = RenderShare.audioItem(render, media: media)
            let card = render.audioMediaId != nil || render.videoCardMediaId != nil ? RenderShare.videoCardItem(render, media: media) : nil
            if audio != nil || card != nil {
                // Side by side when both labels fit on one line each, else stacked full width.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { mediaShareLinks(audio: audio, card: card, fixed: true) }
                    VStack(spacing: 10) { mediaShareLinks(audio: audio, card: card, fixed: false) }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private func mediaShareLinks(audio: ShareableMediaFile?, card: ShareableMediaFile?, fixed: Bool) -> some View {
        if let audio {
            MediaShareButton(file: audio, title: "Share audio", systemImage: "square.and.arrow.up", fixed: fixed)
        }
        if let card {
            MediaShareButton(file: card, title: "Share as video", systemImage: "film", fixed: fixed)
        }
    }

    private var alternates: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Other ways to say it")
            ForEach(Array(render.alternates.enumerated()), id: \.offset) { _, alt in
                AlternateRow(alternate: alt, lang: render.targetLang) { onCopy?(alt.text) }
            }
        }
    }
}

/// Shares a media file as a plain file URL through the system share sheet. Apps such as Instagram
/// only accept a real file URL (what the web app's `navigator.share({ files })` handed over); they
/// ignore the lazily provided file a `ShareLink` with a custom `Transferable` offers. So the file is
/// staged first, then the sheet opens with its URL.
private struct MediaShareButton: View {
    var file: ShareableMediaFile
    var title: String
    var systemImage: String
    var fixed: Bool

    @State private var preparing = false
    @State private var failed = false
    #if canImport(UIKit)
    @State private var staged: StagedShare?
    #endif

    var body: some View {
        #if canImport(UIKit)
        Button {
            guard !preparing else { return }
            preparing = true
            Task {
                defer { preparing = false }
                do {
                    staged = StagedShare(url: try await file.stagedFile())
                } catch {
                    failed = true
                }
            }
        } label: {
            label
        }
        .disabled(preparing)
        .sheet(item: $staged) { share in
            ActivitySheet(url: share.url)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .alert("Couldn't prepare the file to share.", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
        #else
        ShareLink(item: file, preview: SharePreview(file.fileName, icon: Image(systemName: systemImage))) { label }
        #endif
    }

    private var label: some View {
        Label(title, systemImage: systemImage)
            .fixedSize(horizontal: fixed, vertical: false)
            .frame(maxWidth: .infinity)
            .opacity(preparing ? 0.5 : 1)
    }
}

#if canImport(UIKit)
private struct StagedShare: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ActivitySheet: UIViewControllerRepresentable {
    var url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

private struct AlternateRow: View {
    var alternate: Render.Alternate
    var lang: String
    var onCopy: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(alternate.label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(alternate.text)
                    .lineSpacing(4)
                    .messageLanguage(lang)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CopyButton(alternate.text, label: "Copy", accessibilityLabel: "Copy “\(alternate.label)”", prominence: .small, onCopy: onCopy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Palette.insetFill, in: .rect(cornerRadius: 12, style: .continuous))
    }
}

#Preview("Latest reply, full") {
    ScrollView {
        RenderCardView(
            render: PreviewData.replyRender, latest: true,
            media: RenderMedia(audioURL: URL(fileURLWithPath: "/nonexistent.m4a"), makeVideoCard: { URL(fileURLWithPath: "/tmp/card.mp4") }))
            .padding()
    }
    .background(Palette.pageBackground)
}

#Preview("Plain, no audio") {
    ScrollView {
        RenderCardView(render: PreviewData.plainRender).padding()
    }
    .background(Palette.pageBackground)
}

#Preview("Audio failed, dark") {
    ScrollView {
        RenderCardView(render: PreviewData.audioFailedRender).padding()
    }
    .background(Palette.pageBackground)
    .preferredColorScheme(.dark)
}

#Preview("Accessibility size") {
    ScrollView {
        RenderCardView(render: PreviewData.replyRender, latest: true).padding()
    }
    .background(Palette.pageBackground)
    .dynamicTypeSize(.accessibility3)
}
