import SwiftUI
import TranslateCore

/// The meaning of a message: "theirs" for Understand, "mine" for a reply's extracted intent.
public struct IntentCardView: View {
    private let intent: Intent
    private let whose: IntentPerspective
    private let inputKind: InputKind
    private let edited: Bool
    private let rereading: Bool
    private let onEdit: (() -> Void)?
    private let onReread: (() -> Void)?

    /// - Parameters:
    ///   - edited: The user has edited the intent (`Message.intentEdited`).
    ///   - rereading: A re-read with the stronger model is running.
    ///   - onEdit: Shows "Edit" when given.
    ///   - onReread: Shows "Re-read with stronger model" when given.
    public init(
        intent: Intent,
        whose: IntentPerspective,
        inputKind: InputKind,
        edited: Bool = false,
        rereading: Bool = false,
        onEdit: (() -> Void)? = nil,
        onReread: (() -> Void)? = nil
    ) {
        self.intent = intent
        self.whose = whose
        self.inputKind = inputKind
        self.edited = edited
        self.rereading = rereading
        self.onEdit = onEdit
        self.onReread = onReread
    }

    /// The card for a message's intent; nil when the message has none yet.
    public init?(
        message: Message,
        rereading: Bool = false,
        onEdit: (() -> Void)? = nil,
        onReread: (() -> Void)? = nil
    ) {
        guard let intent = message.intent else { return nil }
        self.init(
            intent: intent, whose: IntentPerspective(direction: message.direction), inputKind: message.inputKind,
            edited: message.intentEdited, rereading: rereading, onEdit: onEdit, onReread: onReread)
    }

    private var low: Bool { IntentWording.isLowConfidence(intent.confidence) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Text(intent.gist)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if low {
                InlineWarning(text: IntentWording.lowConfidenceWarning(hasAmbiguities: !intent.ambiguities.isEmpty))
            }
            if edited {
                Hint("Edited by you.")
            }
            feeling
            stanceChips
            speechActs
            if !intent.implied.isEmpty {
                section(IntentWording.Titles.implied) { BulletList(items: intent.implied) }
            }
            if !intent.culturalNotes.isEmpty {
                section(IntentWording.Titles.cultural) {
                    BulletList(items: intent.culturalNotes, marker: "✦", tintedMarker: true)
                }
            }
            if !intent.mustPreserve.isEmpty && whose == .mine {
                section(IntentWording.Titles.mustKeep) {
                    FlowLayout { ForEach(Array(intent.mustPreserve.enumerated()), id: \.offset) { Chip(text: $1) } }
                }
            }
            ambiguities
            if let notes = intent.audioQualityNotes, !notes.isEmpty {
                Hint("Audio: \(notes)")
            }
            transcript
            if !intent.tokens.isEmpty {
                section(IntentWording.Titles.tokens) { TokensView(tokens: intent.tokens, lang: intent.sourceLang) }
            }
            literal
            actions
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(IntentWording.cardAccessibilityLabel(whose))
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            SectionTitle(IntentWording.cardTitle(whose))
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if low { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
                Text(IntentWording.confidenceText(intent.confidence))
            }
            .font(.footnote)
            .foregroundStyle(low ? Palette.warnInk : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(low ? Palette.warnBackground : Palette.insetFill, in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityHint("How sure the reading is")
        }
    }

    private var feeling: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                IntensityDots(intensity: intent.emotion.intensity)
                Text("\(Text(intent.emotion.primary.capitalizedWords).bold())\(Text(" · \(IntentWording.intensityWord(intent.emotion.intensity))").foregroundStyle(.secondary))")
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if !intent.emotion.evidence.isEmpty {
                Text(intent.emotion.evidence)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private var stanceChips: some View {
        FlowLayout {
            Chip(text: intent.stance.register.label)
            Chip(text: IntentWording.stanceChip(intent.stance.directness.rawValue))
            Chip(
                text: IntentWording.stanceChip(intent.stance.sincerity.rawValue),
                style: IntentWording.sincerityIsWarning(intent.stance.sincerity) ? .warn : .normal)
            if let speaker = IntentWording.speakerChip(intent.speakerGender, whose: whose) {
                Chip(text: speaker, style: .quiet)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tone of voice")
        .accessibilityValue(
            [intent.stance.register.label, intent.stance.directness.rawValue, intent.stance.sincerity.rawValue].joined(separator: ", "))
    }

    @ViewBuilder private var speechActs: some View {
        if !intent.speechActs.isEmpty {
            section(IntentWording.actsTitle(whose)) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(intent.speechActs.enumerated()), id: \.offset) { _, act in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(IntentWording.actLabel(act.type, whose))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(act.content)
                                .fixedSize(horizontal: false, vertical: true)
                            if act.needsReply && whose == .theirs {
                                Tag(text: "needs a reply").font(.caption)
                            }
                        }
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    @ViewBuilder private var ambiguities: some View {
        if !intent.ambiguities.isEmpty {
            section(IntentWording.Titles.ambiguities) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(intent.ambiguities.enumerated()), id: \.offset) { _, a in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(RenderWording.quoted(a.span))
                                .fontWeight(.semibold)
                                .messageLanguage(intent.sourceLang)
                            ForEach(Array(a.readings.enumerated()), id: \.offset) { j, reading in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\(j + 1).").foregroundStyle(.secondary).monospacedDigit()
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(reading)
                                            .fontWeight(j == a.chosen ? .semibold : .regular)
                                            .fixedSize(horizontal: false, vertical: true)
                                        if j == a.chosen { Tag(text: "used", quiet: true).font(.caption) }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.leading, 8)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var transcript: some View {
        if IntentWording.showsTranscript(intent, inputKind: inputKind, whose: whose) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    SectionTitle(IntentWording.transcriptTitle(whose))
                    Spacer(minLength: 8)
                    CopyButton(intent.transcript, label: "Copy", accessibilityLabel: "Copy transcript", prominence: .small)
                }
                Text(intent.transcript)
                    .font(.title3)
                    .lineSpacing(4)
                    .messageLanguage(intent.sourceLang)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var literal: some View {
        if !intent.literalTranslation.isEmpty {
            Divider()
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(intent.literalTranslation)
                        .italic()
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Hint("Word-for-word on purpose, to compare with the meaning above.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            } label: {
                Text("Literal translation").fontWeight(.semibold)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if onEdit != nil || onReread != nil {
            FlowLayout(spacing: 10, lineSpacing: 10) {
                if let onEdit {
                    Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
                }
                if let onReread {
                    Button(action: onReread) {
                        Label(rereading ? "Re-reading…" : "Re-read with stronger model", systemImage: "sparkles")
                    }
                    .disabled(rereading)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title)
            content()
        }
    }
}

extension IntentWording {
    /// Section titles that do not depend on whose message it is.
    public enum Titles {
        public static let implied = "Between the lines"
        public static let cultural = "Worth knowing"
        public static let mustKeep = "Must keep"
        public static let ambiguities = "Could also mean"
        public static let tokens = "Word by word"
    }
}

/// Three dots, the first `intensity` filled.
private struct IntensityDots: View {
    var intensity: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...3, id: \.self) { n in
                Circle()
                    .fill(n <= intensity ? AnyShapeStyle(.tint) : AnyShapeStyle(.tint.opacity(0.25)))
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Intensity \(intensity) of 3")
    }
}

/// Word-by-word chips; tapping one shows how it is said and what it means.
struct TokensView: View {
    var tokens: [Intent.Token]
    var lang: String
    @State private var selected: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { i, token in
                    let on = selected == i
                    Button {
                        withAnimation(.snappy) { selected = on ? nil : i }
                    } label: {
                        Text(token.surface)
                            .font(.title3)
                            .messageLanguage(lang)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(on ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(Palette.insetFill), in: .rect(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 1.5)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(token.surface): \(token.gloss)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if let i = selected, tokens.indices.contains(i) {
                let t = tokens[i]
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.surface)
                        .font(.title.weight(.semibold))
                        .messageLanguage(lang)
                    // Languages in the Latin script (Spanish) have none.
                    if !t.romanization.isEmpty {
                        Text(t.romanization).italic().foregroundStyle(.secondary)
                    }
                    Text(t.gloss).fontWeight(.medium)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.tint.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
            } else {
                Hint("Tap a word to see how it's said and what it means.")
            }
        }
    }

    /// For previews and snapshots: start with a token selected.
    init(tokens: [Intent.Token], lang: String, selected: Int? = nil) {
        self.tokens = tokens
        self.lang = lang
        _selected = State(initialValue: selected)
    }
}

#Preview("Theirs, voice message") {
    ScrollView {
        IntentCardView(message: PreviewData.understoodVoiceMessage, onEdit: {}, onReread: {})
            .padding()
    }
    .background(Palette.pageBackground)
}

#Preview("Low confidence, edited, re-reading") {
    ScrollView {
        IntentCardView(message: PreviewData.editedVoiceMessage, rereading: true, onEdit: {}, onReread: {})
            .padding()
    }
    .background(Palette.pageBackground)
}

#Preview("Mine, typed reply") {
    ScrollView {
        IntentCardView(message: PreviewData.readyReply, onEdit: {}, onReread: {})
            .padding()
    }
    .background(Palette.pageBackground)
}

#Preview("Dark, accessibility size") {
    ScrollView {
        IntentCardView(message: PreviewData.understoodVoiceMessage, onEdit: {}, onReread: {})
            .padding()
    }
    .background(Palette.pageBackground)
    .preferredColorScheme(.dark)
    .dynamicTypeSize(.accessibility2)
}

#Preview("Word by word, selected") {
    TokensView(tokens: PreviewData.thaiVoiceIntent.tokens, lang: "th", selected: 2)
        .padding()
}
