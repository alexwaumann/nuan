import SwiftUI
import TranslateCore

#if canImport(UIKit)
    import UIKit
#endif

// Shared look: cards, section titles, chips, tags, a flow layout and the warning palette.
// Semantic system colors only, so light, dark and increased contrast all follow the system.

/// Colors that have no direct system equivalent. Each resolves per appearance.
public enum Palette {
    /// Background of the main content cards (grouped secondary background).
    public static var cardBackground: Color {
        #if canImport(UIKit)
            Color(uiColor: .secondarySystemGroupedBackground)
        #else
            Color(nsColor: .controlBackgroundColor)
        #endif
    }

    /// Page background behind cards (grouped background).
    public static var pageBackground: Color {
        #if canImport(UIKit)
            Color(uiColor: .systemGroupedBackground)
        #else
            Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// Quiet fill for chips, alternates and other inset surfaces.
    public static var insetFill: Color {
        #if canImport(UIKit)
            Color(uiColor: .tertiarySystemFill)
        #else
            Color.secondary.opacity(0.12)
        #endif
    }

    /// Text and icons on a warning background (web `--warn-ink`).
    public static let warnInk = dynamic(light: (0x6E, 0x46, 0x00), dark: (0xF2, 0xCD, 0x86))
    /// Warning background (web `--warn-bg`).
    public static let warnBackground = dynamic(light: (0xFB, 0xF0, 0xDA), dark: (0x35, 0x2A, 0x15))
    /// Warning border (web `--warn-line`).
    public static let warnLine = dynamic(light: (0xEC, 0xD2, 0x9C), dark: (0x5C, 0x47, 0x20))
    /// Recording indicator.
    public static let recording = Color.red

    private static func dynamic(light: (Int, Int, Int), dark: (Int, Int, Int)) -> Color {
        #if canImport(UIKit)
            Color(
                uiColor: UIColor { traits in
                    let c = traits.userInterfaceStyle == .dark ? dark : light
                    return UIColor(red: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
                })
        #else
            Color(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    let c = isDark ? dark : light
                    return NSColor(red: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
                })
        #endif
    }
}

// MARK: - Card

struct CardModifier: ViewModifier {
    var highlighted: Bool

    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.cardBackground, in: .rect(cornerRadius: 22, style: .continuous))
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(.tint.opacity(0.45), lineWidth: 1.5)
                }
            }
    }
}

extension View {
    /// A content card: grouped secondary background, continuous corners, no glass (content is never glass).
    public func cardStyle(highlighted: Bool = false) -> some View {
        modifier(CardModifier(highlighted: highlighted))
    }

    /// Text in a message's own language: the typesetting language picks line heights that keep Thai
    /// marks above and below the line from clipping.
    func messageLanguage(_ code: String) -> some View {
        typesettingLanguage(Locale.Language(identifier: code))
    }
}

// MARK: - Section title ("eyebrow")

/// Small uppercase section title (web `.eyebrow`). A heading for VoiceOver.
struct SectionTitle: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Chips and tags

/// A rounded chip (web `.chip`).
struct Chip: View {
    enum Style { case normal, quiet, warn }

    var text: String
    var style: Style = .normal

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(background, in: .capsule)
    }

    private var foreground: Color {
        switch style {
        case .normal: .primary
        case .quiet: .secondary
        case .warn: Palette.warnInk
        }
    }

    private var background: Color {
        style == .warn ? Palette.warnBackground : Palette.insetFill
    }
}

/// A small accent label (web `.tag`); `quiet` is the grey variant.
struct Tag: View {
    var text: String
    var quiet: Bool = false

    var body: some View {
        Text(text)
            .font(.subheadline.weight(quiet ? .medium : .semibold))
            .foregroundStyle(quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(quiet ? AnyShapeStyle(Palette.insetFill) : AnyShapeStyle(.tint.opacity(0.14)), in: .capsule)
    }
}

/// A bulleted list (web `.notes`). `marker` replaces the bullet (cultural notes use "✦").
struct BulletList: View {
    var items: [String]
    var marker: String = "•"
    /// Marker color; secondary by default, `true` for the tint (cultural notes).
    var tintedMarker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(marker)
                        .foregroundStyle(tintedMarker ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    Text(item)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// A line with a warning symbol (web `.inline-warning`).
struct InlineWarning: View {
    var text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.subheadline)
        .foregroundStyle(Palette.warnInk)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.warnBackground, in: .rect(cornerRadius: 12, style: .continuous))
    }
}

/// Secondary small text (web `.hint`).
struct Hint: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Flow layout

/// Lays subviews out left to right, wrapping onto new lines (chips, word tokens).
public struct FlowLayout: Layout {
    public var spacing: CGFloat
    public var lineSpacing: CGFloat

    public init(spacing: CGFloat = 6, lineSpacing: CGFloat = 6) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in row.items {
                let size = item.size
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), anchor: .topLeading,
                    proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// Greedy line breaking. A subview wider than the line gets a line of its own, sized to the line.
    func arrange(width maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        FlowLayout.arrange(sizes: subviews.map { sv in
            let ideal = sv.sizeThatFits(.unspecified)
            return ideal.width > maxWidth ? sv.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil)) : ideal
        }, maxWidth: maxWidth, spacing: spacing)
    }

    static func arrange(sizes: [CGSize], maxWidth: CGFloat, spacing: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (i, size) in sizes.enumerated() {
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append((i, size))
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Layout helpers

/// HStack normally, VStack at accessibility text sizes (side-by-side controls that must not squeeze).
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var spacing: CGFloat
    @ViewBuilder var content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: spacing))
        layout { content }
    }
}

extension String {
    /// First character uppercased (CSS `::first-letter { text-transform: uppercase }`).
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }

    /// Every word capitalized (CSS `text-transform: capitalize`): only first letters change.
    var capitalizedWords: String {
        split(separator: " ", omittingEmptySubsequences: false).map { String($0).capitalizedFirst }.joined(separator: " ")
    }
}
