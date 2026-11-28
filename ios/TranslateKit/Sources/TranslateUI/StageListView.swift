import SwiftUI
import TranslateCore

/// The staged progress list (web MessageView `StageList`), from Core's `Progress.stages`.
public struct StageListView: View {
    private let stages: [Stage]
    private let hint: String?

    /// - Parameter hint: Shown under the list while working, e.g. `UIFormat.workingHint(inputKind:)`.
    public init(stages: [Stage], hint: String? = nil) {
        self.stages = stages
        self.hint = hint
    }

    /// The stages of a message, with the working hint while it is still being processed.
    public init(message: Message, renderPending: Bool) {
        let working = message.status != .ready && message.status != .failed
        self.init(
            stages: Progress.stages(for: message, renderPending: renderPending),
            hint: working ? UIFormat.workingHint(inputKind: message.inputKind) : nil)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(stages, id: \.key) { stage in
                    StageRow(stage: stage)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Progress")
            if let hint {
                Hint(hint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StageRow: View {
    var stage: Stage
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 22

    var body: some View {
        let size = iconSize
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon
                .frame(width: size, height: size)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + size * 0.3 }
            Text(stage.label)
                .font(.body.weight(stage.state == .active ? .semibold : .regular))
                .foregroundStyle(textStyle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StageListView.accessibilityText(stage))
    }

    @ViewBuilder private var icon: some View {
        switch stage.state {
        case .done:
            Image(systemName: "checkmark.circle.fill").resizable().scaledToFit().foregroundStyle(.tint)
        case .active:
            ProgressView().controlSize(.small)
        case .todo:
            Image(systemName: "circle").resizable().scaledToFit().foregroundStyle(.tertiary)
        case .failed:
            Image(systemName: "xmark.circle.fill").resizable().scaledToFit().foregroundStyle(.red)
        }
    }

    private var textStyle: AnyShapeStyle {
        switch stage.state {
        case .done: AnyShapeStyle(.secondary)
        case .active: AnyShapeStyle(.primary)
        case .todo: AnyShapeStyle(.tertiary)
        case .failed: AnyShapeStyle(Color.red)
        }
    }
}

extension StageListView {
    /// What VoiceOver reads for a stage: "Understanding (in progress)".
    nonisolated public static func accessibilityText(_ stage: Stage) -> String {
        switch stage.state {
        case .active: "\(stage.label) (in progress)"
        case .done: "\(stage.label), done"
        case .failed: "\(stage.label), failed"
        case .todo: stage.label
        }
    }
}

#Preview("Stages") {
    ScrollView {
        VStack(spacing: 16) {
            StageListView(message: PreviewData.understandingVoiceMessage, renderPending: false).cardStyle()
            StageListView(message: PreviewData.extractingVideoMessage, renderPending: false).cardStyle()
            StageListView(message: PreviewData.replyAwaitingRender, renderPending: true).cardStyle()
            StageListView(message: PreviewData.failedVoiceMessage, renderPending: false).cardStyle()
        }
        .padding()
    }
    .background(Palette.pageBackground)
}
