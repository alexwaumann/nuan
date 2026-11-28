import Foundation

/// Display helpers (web/src/lib/format.ts).
public enum Format {
    /// The language's English name, matching the code or its region form ("th-TH"); else the code uppercased.
    public static func languageName(_ code: String, languages: [LanguageInfo] = Languages.list()) -> String {
        let base = code.lowercased()
        let hit =
            languages.first { $0.code.lowercased() == base }
            ?? languages.first { base.hasPrefix($0.code.lowercased() + "-") }
        return hit?.name ?? code.uppercased()
    }

    /// "just now", "5 min ago", "2 h ago", "yesterday", then a short date ("Mar 4", or "Mar 4, 2025"
    /// in another year). "" for an unparseable timestamp.
    public static func relativeTime(
        _ iso: String,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard let t = Timestamp.date(from: iso) else { return "" }
        let diff = max(0, now.timeIntervalSince(t))
        let min = Int(diff / 60)
        if min < 1 { return "just now" }
        if min < 60 { return "\(min) min ago" }
        let h = min / 60
        if h < 24 { return "\(h) h ago" }
        let startOfToday = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday), t >= yesterday { return "yesterday" }
        let sameYear = calendar.component(.year, from: t) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day()
        if !sameYear { style = style.year() }
        return t.formatted(style)
    }

    /// Date and time in the user's locale; "" for an unparseable timestamp.
    public static func fullTime(_ iso: String) -> String {
        guard let t = Timestamp.date(from: iso) else { return "" }
        return t.formatted(date: .numeric, time: .standard)
    }

    /// One line to represent a message in a list.
    public static func messageSummary(_ m: Message) -> String {
        if let gist = m.intent?.gist, !gist.isEmpty { return gist }
        if m.direction == .reply, let first = m.renders.first { return first.text }
        if let text = m.inputText, !text.isEmpty { return text }
        if m.status == .failed { return m.error ?? "Failed" }
        switch m.inputKind {
        case .video: return "Screen recording"
        case .audio: return "Voice message"
        case .text: return "Message"
        }
    }
}

extension Register {
    /// "Intimate", "Casual", ...
    public var label: String {
        switch self {
        case .intimate: "Intimate"
        case .casual: "Casual"
        case .polite: "Polite"
        case .formal: "Formal"
        }
    }

    /// Who the register suits, lowercase ("partner, closest friends").
    public var hint: String {
        switch self {
        case .intimate: "partner, closest friends"
        case .casual: "friends"
        case .polite: "acquaintances, elders"
        case .formal: "official, strangers"
        }
    }

    /// The hint in sentence case ("Acquaintances, elders").
    public var hintSentence: String {
        hint.prefix(1).uppercased() + hint.dropFirst()
    }
}
