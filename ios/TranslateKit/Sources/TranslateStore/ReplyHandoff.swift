import Foundation

/// "Reply in Nuan" in the share extension: a note in the App Group container naming the message
/// the app should open a reply to. The app takes it the next time it becomes active, so the reply
/// still starts in the right place when the extension could not open the app itself.
public enum ReplyHandoff {
    /// A note older than this is ignored: opening the app much later should not jump to a reply.
    public static let maxAge: TimeInterval = 600

    private static func url(in paths: AppPaths) -> URL {
        paths.root.appending(path: "reply-handoff", directoryHint: .notDirectory)
    }

    /// Leaves the note, replacing an earlier one.
    public static func leave(messageId: String, in paths: AppPaths, now: Date = Date()) throws {
        let text = "\(messageId)\n\(Int(now.timeIntervalSince1970))"
        try Data(text.utf8).write(to: url(in: paths), options: .atomic)
    }

    /// Removes the note and returns its message id, or nil when there is none or it is too old.
    public static func take(from paths: AppPaths, now: Date = Date()) -> String? {
        let url = url(in: paths)
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard lines.count == 2, let left = TimeInterval(lines[1]) else { return nil }
        let age = now.timeIntervalSince1970 - left
        guard age >= 0, age <= maxAge else { return nil }
        return String(lines[0])
    }
}
