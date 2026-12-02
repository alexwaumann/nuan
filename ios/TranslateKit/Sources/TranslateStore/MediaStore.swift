import Foundation
import GRDB
import TranslateCore

/// `media` rows.
public struct MediaRepository: Sendable {
    let db: AppDatabase

    /// Inserts a row, or for an existing id (a rebuilt card) updates file, mime, size and clears
    /// `purgedAt` while keeping `createdAt`, so retention still counts from the original.
    public func upsert(_ row: MediaRow) throws {
        try db.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO media (id, file, mime, kind, size, messageId, createdAt, purgedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET file = excluded.file, mime = excluded.mime, size = excluded.size,
                      purgedAt = NULL
                    """,
                arguments: [row.id, row.file, row.mime, row.kind, row.size, row.messageId, row.createdAt, row.purgedAt])
        }
    }

    public func get(_ id: String) throws -> MediaRow? {
        try db.writer.read { try MediaRow.fetchOne($0, key: id) }
    }

    /// Rows whose file has not been purged.
    public func live() throws -> [MediaRow] {
        try db.writer.read { try MediaRow.fetchAll($0, sql: "SELECT * FROM media WHERE purgedAt IS NULL") }
    }

    public func forMessage(_ messageId: String) throws -> [MediaRow] {
        try db.writer.read { try MediaRow.fetchAll($0, sql: "SELECT * FROM media WHERE messageId = ?", arguments: [messageId]) }
    }

    public func markPurged(_ id: String) throws {
        let now = db.nowString()
        try db.writer.write { try $0.execute(sql: "UPDATE media SET purgedAt = ? WHERE id = ?", arguments: [now, id]) }
    }

    public func deleteForMessage(_ messageId: String) throws {
        try db.writer.write { try $0.execute(sql: "DELETE FROM media WHERE messageId = ?", arguments: [messageId]) }
    }

    public func delete(_ id: String) throws {
        try db.writer.write { try $0.execute(sql: "DELETE FROM media WHERE id = ?", arguments: [id]) }
    }
}

/// Media files under `AppPaths.media`. Rows store paths
/// relative to `Media/` ("audio/<id>.m4a"), so a restored container still resolves.
public struct MediaStore: Sendable {
    public let paths: AppPaths
    public let db: AppDatabase

    /// Transient `Inbox`/`Tmp` entries older than this are removed by `sweep` (6 hours).
    public static let transientMaxAge: TimeInterval = 6 * 3600

    public init(paths: AppPaths, db: AppDatabase) {
        self.paths = paths
        self.db = db
    }

    /// A reserved id and path for a new media file. Write the file, then `register` it.
    public struct Allocation: Sendable, Hashable {
        public var id: String
        public var kind: MediaKind
        /// Relative to `AppPaths.media`.
        public var relativePath: String
        public var url: URL
    }

    /// A live media file.
    public struct Resolved: Sendable, Hashable {
        public var id: String
        public var url: URL
        public var mime: String
        public var size: Int64
        public var kind: MediaKind
    }

    /// Mime type by extension.
    public static func mime(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "m4a": "audio/mp4"
        case "mp4": "video/mp4"
        case "wav": "audio/wav"
        case "ogg", "oga", "opus": "audio/ogg"
        default: "application/octet-stream"
        }
    }

    /// Reserves an id and a path in the kind's folder. `ext` without the dot ("m4a", "mp4", "wav").
    public func allocate(_ kind: MediaKind, ext: String) -> Allocation {
        let id = newStoreId()
        let rel = "\(kind.folder)/\(id).\(ext)"
        return Allocation(id: id, kind: kind, relativePath: rel, url: paths.media.appending(path: rel, directoryHint: .notDirectory))
    }

    /// Records a written allocation (size from the file). Returns the row.
    @discardableResult
    public func register(_ a: Allocation, messageId: String?) throws -> MediaRow {
        let size = try Self.fileSize(a.url)
        let ext = (a.relativePath as NSString).pathExtension
        let row = MediaRow(
            id: a.id, file: a.relativePath, mime: Self.mime(forExtension: ext), kind: a.kind, size: size,
            messageId: messageId, createdAt: db.nowString())
        try db.mediaRows.upsert(row)
        return try db.mediaRows.get(a.id) ?? row
    }

    /// The live file for a media id, or nil when unknown, purged or missing on disk.
    public func resolve(_ id: String) throws -> Resolved? {
        guard let row = try db.mediaRows.get(id), row.purgedAt == nil else { return nil }
        let url = paths.media.appending(path: row.file, directoryHint: .notDirectory)
        guard let size = try? Self.fileSize(url) else { return nil }
        return Resolved(id: row.id, url: url, mime: row.mime, size: size, kind: row.kind)
    }

    /// Removes the files and rows of these media ids (a live conversation's turns).
    public func delete(ids: [String]) throws {
        for id in ids {
            if let row = try db.mediaRows.get(id) {
                try? FileManager.default.removeItem(at: paths.media.appending(path: row.file, directoryHint: .notDirectory))
            }
            try db.mediaRows.delete(id)
        }
    }

    /// Removes every file and row of a message.
    public func deleteForMessage(_ messageId: String) throws {
        for row in try db.mediaRows.forMessage(messageId) {
            try? FileManager.default.removeItem(at: paths.media.appending(path: row.file, directoryHint: .notDirectory))
        }
        try db.mediaRows.deleteForMessage(messageId)
    }

    // MARK: Audio cards

    /// What to do about a render's audio card.
    public enum CardState: Sendable, Hashable {
        /// No card expected (no audio or no card id), or the audio is gone too.
        case none
        /// The card file is there.
        case present(Resolved)
        /// The card file is missing (e.g. not restored from backup) but the audio is present:
        /// rebuild it from `audio` into `target`, then `register(target, messageId:)` keeps the id.
        case missing(audio: Resolved, target: Allocation)
    }

    public func cardState(for render: Render) throws -> CardState {
        guard let cardId = render.videoCardMediaId, let audioId = render.audioMediaId else { return .none }
        if let card = try resolve(cardId) { return .present(card) }
        guard let audio = try resolve(audioId) else { return .none }
        let rel = try db.mediaRows.get(cardId)?.file ?? "\(MediaKind.renderCard.folder)/\(cardId).mp4"
        let target = Allocation(
            id: cardId, kind: .renderCard, relativePath: rel, url: paths.media.appending(path: rel, directoryHint: .notDirectory))
        return .missing(audio: audio, target: target)
    }

    // MARK: Retention

    /// Retention: media files whose row is older than `retentionDays` are removed
    /// and their rows marked purged (0 keeps everything; text stays). `Inbox`/`Tmp` entries older
    /// than 6 hours always go, except an `Inbox` file a message still waits to ingest. Returns
    /// the number of media files purged.
    @discardableResult
    public func sweep(retentionDays: Int, now: Date = Date()) throws -> Int {
        var removed = 0
        let fm = FileManager.default
        if retentionDays > 0 {
            let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
            for row in try db.mediaRows.live() {
                guard let created = Timestamp.date(from: row.createdAt), created < cutoff else { continue }
                try? fm.removeItem(at: paths.media.appending(path: row.file, directoryHint: .notDirectory))
                try db.mediaRows.markPurged(row.id)
                removed += 1
            }
        }
        let keep = try pendingInputURLs()
        for dir in [paths.inbox, paths.tmp] {
            let entries = (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [])) ?? []
            for url in entries {
                if keep.contains(url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)) { continue }
                guard let m = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                    now.timeIntervalSince(m) > Self.transientMaxAge
                else { continue }
                try? fm.removeItem(at: url)
            }
        }
        return removed
    }

    private func pendingInputURLs() throws -> Set<String> {
        let rels = try db.writer.read {
            try String.fetchAll($0, sql: "SELECT pendingInputPath FROM messages WHERE pendingInputPath IS NOT NULL")
        }
        return Set(rels.map { paths.url(forRelativePath: $0).standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false) })
    }

    static func fileSize(_ url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        guard (attrs[.type] as? FileAttributeType) == .typeRegular else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }
}
