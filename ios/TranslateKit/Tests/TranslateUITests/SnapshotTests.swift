#if canImport(UIKit)
    import SwiftUI
    import Testing
    import TranslateCore
    import TranslateTestSupport
    import UIKit
    @testable import TranslateUI

    /// Renders each main view in its key states (light and dark, default and an accessibility text
    /// size) to prove it lays out, and writes PNGs for a human look. Set `SNAPSHOT_DIR` (via
    /// `TEST_RUNNER_SNAPSHOT_DIR` for xcodebuild) to choose where; default is the temp directory.
    @Suite("Rendered views")
    @MainActor
    struct SnapshotTests {
        static let width: CGFloat = 393

        enum Variant: String, CaseIterable {
            case light, dark, lightAX = "light-ax3", darkAX = "dark-ax3"

            var scheme: ColorScheme { self == .dark || self == .darkAX ? .dark : .light }
            var size: DynamicTypeSize { self == .lightAX || self == .darkAX ? .accessibility3 : .large }
        }

        static var outputDir: URL {
            let env = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"]
            let url = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appending(path: "TranslateUISnapshots")
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        /// Renders with ImageRenderer, writes `<name>-<variant>.png`, returns the point size.
        @discardableResult
        func render(_ name: String, _ variant: Variant, @ViewBuilder _ content: () -> some View) throws -> CGSize {
            let view = content()
                .padding(16)
                .frame(width: Self.width)
                .background(Palette.pageBackground)
                .environment(\.colorScheme, variant.scheme)
                .environment(\.dynamicTypeSize, variant.size)
                .tint(Color(red: 0.18, green: 0.44, blue: 0.41))
            let renderer = ImageRenderer(content: view)
            renderer.scale = variant.size.isAccessibilitySize ? 1 : 2
            renderer.proposedSize = ProposedViewSize(width: Self.width, height: nil)
            let image = try #require(renderer.uiImage, "\(name) did not render")
            #expect(image.size.width == Self.width)
            #expect(image.size.height > 40)
            let data = try #require(image.pngData())
            try data.write(to: Self.outputDir.appending(path: "\(name)-\(variant.rawValue).png"))
            return image.size
        }

        /// Lays the view out in a hosting controller at the variant's appearance and text size and
        /// returns its fitting height. Used for Form-based views, which ImageRenderer cannot draw and
        /// which the scene-less test host cannot put on screen (they were checked in a simulator app).
        func layOut(_ variant: Variant, @ViewBuilder _ content: () -> some View) -> CGFloat {
            let controller = UIHostingController(rootView: content().environment(\.dynamicTypeSize, variant.size))
            controller.overrideUserInterfaceStyle = variant.scheme == .dark ? .dark : .light
            controller.view.frame = CGRect(x: 0, y: 0, width: Self.width, height: 852)
            controller.view.layoutIfNeeded()
            return controller.sizeThatFits(in: CGSize(width: Self.width, height: 852)).height
        }

        @Test(arguments: Variant.allCases)
        func intentCards(_ v: Variant) throws {
            let normal = try render("intent-theirs", v) {
                IntentCardView(message: PreviewData.understoodVoiceMessage, onEdit: {}, onReread: {})
            }
            try render("intent-low-confidence", v) {
                IntentCardView(message: PreviewData.editedVoiceMessage, rereading: true, onEdit: {}, onReread: {})
            }
            try render("intent-mine", v) {
                IntentCardView(message: PreviewData.readyReply, onEdit: {}, onReread: {})
            }
            try render("tokens-selected", v) {
                TokensView(tokens: PreviewData.thaiVoiceIntent.tokens, lang: "th", selected: 6).cardStyle()
            }
            if v.size.isAccessibilitySize {
                #expect(normal.height > 1500)
            }
        }

        @Test(arguments: Variant.allCases)
        func renderCards(_ v: Variant) throws {
            let audio = Fixtures.media("reply.m4a")
            try render("render-latest", v) {
                RenderCardView(
                    render: PreviewData.replyRender, latest: true,
                    media: RenderMedia(audioURL: audio, makeVideoCard: { audio }))
            }
            try render("render-plain", v) { RenderCardView(render: PreviewData.plainRender) }
            try render("render-audio-failed", v) { RenderCardView(render: PreviewData.audioFailedRender) }
        }

        @Test(arguments: Variant.allCases)
        func progressAndErrors(_ v: Variant) throws {
            try render("stages", v) {
                VStack(spacing: 16) {
                    StageListView(message: PreviewData.understandingVoiceMessage, renderPending: false).cardStyle()
                    StageListView(message: PreviewData.extractingVideoMessage, renderPending: false).cardStyle()
                    StageListView(message: PreviewData.replyAwaitingRender, renderPending: true).cardStyle()
                    StageListView(message: PreviewData.failedVoiceMessage, renderPending: false).cardStyle()
                    StageListView(message: PreviewData.failedRenderMessage, renderPending: false).cardStyle()
                }
            }
            try render("errors", v) {
                VStack(spacing: 16) {
                    ErrorBanner(PreviewData.failedVoiceMessage.error ?? "") {}
                    ErrorBanner("Your Gemini API key was rejected. Update it in Settings.")
                }
            }
        }

        @Test(arguments: Variant.allCases)
        func recorder(_ v: Variant) throws {
            try render("recorder", v) {
                VStack(spacing: 16) {
                    RecorderView(recorder: PreviewRecorder()) { _, _ in }
                    RecorderView(recorder: PreviewRecorder(phase: .recording, elapsed: 65, level: 0.6)) { _, _ in }
                    RecorderView(recorder: PreviewRecorder(phase: .paused, elapsed: 421)) { _, _ in }
                    RecorderView(recorder: PreviewRecorder(phase: .failed(message: "Microphone access is off."))) { _, _ in }
                }
            }
        }

        @Test(arguments: Variant.allCases)
        func controls(_ v: Variant) throws {
            // Toggles and sliders are UIKit-backed and show as placeholders in ImageRenderer output;
            // the layout around them is what this checks.
            try render("reply-controls", v) {
                VStack(spacing: 16) {
                    ReplyControlsView(values: .constant(ReplyDefaults(contact: PreviewData.nok, settings: PreviewData.settings)))
                        .cardStyle()
                    AudioPlayerView(model: PreviewAudio.model(duration: 75, at: 31)).cardStyle()
                    CopyButton("x", label: "Copy text", prominence: .primary)
                }
            }
            let form = layOut(v) {
                Form {
                    ContactMenu("To", contacts: PreviewData.contacts, selection: .constant(PreviewData.nok.id))
                    LanguageMenu("Their language", selection: .constant("th"))
                    ToneMenu(selection: .constant(.auto))
                    RegisterMenu(selection: .constant(.polite))
                    VoiceMenu(selection: .constant("Kore"), audition: { _ in URL(fileURLWithPath: "/") })
                }
            }
            #expect(form > 0)
        }

        @Test(arguments: Variant.allCases)
        func editor(_ v: Variant) {
            #expect(layOut(v) { IntentEditorView(intent: PreviewData.thaiVoiceIntent, whose: .theirs, onCancel: {}, onSave: { _ in true }) } > 0)
            let failed = IntentEditorModel(intent: PreviewData.replyIntent, whose: .mine)
            failed.draft.gist = ""
            #expect(layOut(v) { IntentEditorView(model: failed, onCancel: {}, onSave: { _ in true }) } > 0)
        }
    }
#endif
