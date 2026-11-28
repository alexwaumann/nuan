import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Writes text to the system pasteboard. Replace it through the environment (`\.clipboard`) in
/// previews and tests.
public struct ClipboardAction: Sendable {
    private let write: @MainActor @Sendable (String) -> Void

    public init(_ write: @escaping @MainActor @Sendable (String) -> Void) {
        self.write = write
    }

    @MainActor public func callAsFunction(_ text: String) { write(text) }

    /// The general pasteboard.
    public static let system = ClipboardAction { text in
        #if canImport(UIKit)
            UIPasteboard.general.string = text
        #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

extension EnvironmentValues {
    @Entry public var clipboard: ClipboardAction = .system
}

/// Copy with a brief "Copied" confirmation (web CopyButton.tsx).
public struct CopyButton: View {
    /// How prominent the button is.
    public enum Prominence: Sendable {
        /// Full-width primary action ("Copy text" on a render).
        case primary
        /// Normal bordered button.
        case standard
        /// Small, quiet button next to a section title or a list row.
        case small
    }

    /// How long "Copied" stays (web `useFlash` default).
    public static let confirmationDuration: Duration = .milliseconds(1800)

    private let text: String
    private let label: String
    private let accessibilityLabelText: String?
    private let prominence: Prominence
    private let onCopy: (() -> Void)?

    @Environment(\.clipboard) private var clipboard
    @State private var copiedCount = 0
    @State private var showingCopied = false

    /// - Parameters:
    ///   - text: What goes on the pasteboard.
    ///   - label: Button title before copying ("Copy", "Copy text").
    ///   - accessibilityLabel: VoiceOver label when the title alone is ambiguous ("Copy transcript").
    ///   - onCopy: Called after copying (e.g. to log the last-used render).
    public init(
        _ text: String,
        label: String = "Copy",
        accessibilityLabel: String? = nil,
        prominence: Prominence = .standard,
        onCopy: (() -> Void)? = nil
    ) {
        self.text = text
        self.label = label
        self.accessibilityLabelText = accessibilityLabel
        self.prominence = prominence
        self.onCopy = onCopy
    }

    public var body: some View {
        styled(
            Button {
                clipboard(text)
                copiedCount += 1
                showingCopied = true
                onCopy?()
            } label: {
                Label(showingCopied ? "Copied" : label, systemImage: showingCopied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: prominence == .primary ? .infinity : nil, minHeight: prominence == .primary ? 30 : nil)
            }
        )
        .accessibilityLabel(showingCopied ? "Copied" : (accessibilityLabelText ?? label))
        .sensoryFeedback(.success, trigger: copiedCount)
        .task(id: copiedCount) {
            guard copiedCount > 0 else { return }
            try? await Task.sleep(for: Self.confirmationDuration)
            if !Task.isCancelled { showingCopied = false }
        }
    }

    @ViewBuilder
    private func styled(_ button: some View) -> some View {
        switch prominence {
        case .primary:
            button.buttonStyle(.glassProminent).controlSize(.large)
        case .standard:
            button.buttonStyle(.bordered)
        case .small:
            button.buttonStyle(.bordered).controlSize(.small)
        }
    }
}

#Preview("Copy buttons") {
    VStack(spacing: 16) {
        CopyButton("พรุ่งนี้เจอกันนะ", label: "Copy text", prominence: .primary)
        CopyButton("Hello", accessibilityLabel: "Copy transcript")
        CopyButton("Hello", prominence: .small)
    }
    .padding()
}
