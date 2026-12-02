import Foundation
import GRDB
import TranslateCore

/// Messages and their renders, plus the cross-process
/// leases and the recovery queries the job runner needs.
public struct MessageRepository: Sendable {
    let db: AppDatabase

    /// Statuses of a message that is still being worked on.
    public static let inFlightStatuses: [MessageStatus] = [.queued, .extractingAudio, .understanding]

    // MARK: Create / read

    /// Inserts a message with status `queued` and returns it.
    @discardableResult
    public func create(_ new: NewMessage) throws -> Message {
        let now = db.nowString()
        var row = MessageRow(
            id: new.id ?? newStoreId(), contactId: new.contactId, direction: new.direction, sourceLang: new.sourceLang,
            targetLang: new.targetLang, inputKind: new.inputKind, inputText: new.inputText,
            pendingInputPath: new.pendingInputPath, status: .queued, createdAt: new.createdAt ?? now, updatedAt: now)
        row.pendingRender = new.pendingRender
        try db.writer.write { try row.insert($0) }
        return row.message(renders: [])
    }

    /// The message with its renders (oldest first), or nil.
    public func get(_ id: String) throws -> Message? {
        try db.writer.read { try Self.fetchMessage($0, id: id) }
    }

    /// The full stored row (job columns included), or nil.
    public func row(_ id: String) throws -> MessageRow? {
        try db.writer.read { try MessageRow.fetchOne($0, key: id) }
    }

    /// The message plus its job state, or nil.
    public func snapshot(_ id: String) throws -> MessageSnapshot? {
        try db.writer.read { try Self.fetchSnapshot($0, id: id) }
    }

    /// History, newest first, ordered by `(createdAt, id)` descending.
    /// - Parameters:
    ///   - contactId: only messages with this person.
    ///   - limit: clamped to 1...200 (default 50).
    ///   - before: only messages strictly after this cursor in that order (the next page).
    public func list(contactId: String? = nil, limit: Int = 50, before: MessageCursor? = nil) throws -> [Message] {
        try db.writer.read { try Self.fetchList($0, contactId: contactId, limit: limit, before: before) }
    }

    /// `list` with the cursor given as a message id; an unknown id means no
    /// cursor.
    public func list(contactId: String? = nil, limit: Int = 50, beforeId: String) throws -> [Message] {
        try db.writer.read { db in
            let ref = try MessageRow.fetchOne(db, key: beforeId)
            return try Self.fetchList(
                db, contactId: contactId, limit: limit, before: ref.map { MessageCursor(createdAt: $0.createdAt, id: $0.id) })
        }
    }

    /// Most recent messages with `contactId` that have an intent, excluding `excludeId`, oldest first
    /// (prompt history).
    public func recentWithContact(_ contactId: String, excluding excludeId: String, limit n: Int) throws -> [Message] {
        try db.writer.read { db in
            let rows = try MessageRow.fetchAll(
                db,
                sql: "SELECT * FROM messages WHERE contactId = ? ORDER BY createdAt DESC, id DESC LIMIT ?",
                arguments: [contactId, n + 1])
            let picked = Array(rows.filter { $0.id != excludeId && $0.intentJSON != nil }.prefix(n).reversed())
            return try Self.attachRenders(db, picked)
        }
    }

    // MARK: Update / delete

    /// Reads, changes and writes a message row in one transaction; `updatedAt` is set to now.
    /// Do not change the lease columns here (use `claim` / `renew` / `release`).
    /// Throws `.notFound` when the message is gone.
    @discardableResult
    public func update(_ id: String, _ change: (inout MessageRow) throws -> Void) throws -> MessageRow {
        let now = db.nowString()
        return try db.writer.write { db in
            guard var row = try MessageRow.fetchOne(db, key: id) else { throw StoreError(.notFound, "Message not found") }
            try change(&row)
            row.id = id
            row.updatedAt = now
            try row.update(db)
            return row
        }
    }

    /// Deletes the message and its renders. Media files and rows go through
    /// `MediaStore.deleteForMessage` (call it first). Returns false when there was no such message.
    @discardableResult
    public func delete(_ id: String) throws -> Bool {
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM renders WHERE messageId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [id])
            return db.changesCount > 0
        }
    }

    // MARK: Renders

    /// Renders of a message, oldest first.
    public func renders(for messageId: String) throws -> [Render] {
        try db.writer.read { try Self.fetchRenders($0, messageIds: [messageId])[messageId] ?? [] }
    }

    /// Inserts a render row.
    public func insertRender(_ render: Render) throws {
        try db.writer.write { try Self.insertRender($0, render) }
    }

    /// Inserts the render and clears the message's pending render request and its job in one
    /// transaction.
    public func completeRender(_ render: Render) throws {
        let now = db.nowString()
        try db.writer.write { db in
            try Self.insertRender(db, render)
            try db.execute(
                sql: "UPDATE messages SET pendingRenderJSON = NULL, renderJobId = NULL, updatedAt = ? WHERE id = ?",
                arguments: [now, render.messageId])
        }
    }

    /// Sets (or clears) the render request a job should run next.
    public func setPendingRender(_ id: String, _ request: RenderRequest?) throws {
        try update(id) { $0.pendingRender = request }
    }

    static func insertRender(_ db: Database, _ render: Render) throws {
        guard let json = StoreJSON.encode(render) else { throw StoreError(.invalid, "Render could not be encoded.") }
        try db.execute(
            sql: "INSERT INTO renders (id, messageId, json, createdAt) VALUES (?, ?, ?, ?)",
            arguments: [render.id, render.messageId, json, render.createdAt])
    }

    // MARK: Leases

    /// Takes the lease on a message for `owner` ("app" or "ext:<uuid>") until `now + duration`.
    /// Succeeds only when the message exists and nobody holds an unexpired lease; a single UPDATE, so
    /// exactly one of several racing processes wins.
    public func claim(
        _ id: String, owner: String, now: Date, duration: TimeInterval = AppDatabase.leaseDuration
    ) throws -> Bool {
        let t = now.timeIntervalSince1970
        return try db.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE messages SET leaseOwner = ?, leaseUntil = ?
                    WHERE id = ? AND (leaseOwner IS NULL OR leaseUntil IS NULL OR leaseUntil <= ?)
                    """,
                arguments: [owner, t + duration, id, t])
            return db.changesCount == 1
        }
    }

    /// Extends `owner`'s lease to `now + duration`. False when the lease now belongs to someone
    /// else (or was released): the job must stop.
    public func renew(
        _ id: String, owner: String, now: Date, duration: TimeInterval = AppDatabase.leaseDuration
    ) throws -> Bool {
        try db.writer.write { db in
            try db.execute(
                sql: "UPDATE messages SET leaseUntil = ? WHERE id = ? AND leaseOwner = ?",
                arguments: [now.timeIntervalSince1970 + duration, id, owner])
            return db.changesCount == 1
        }
    }

    /// Drops `owner`'s lease. No effect when someone else holds it.
    public func release(_ id: String, owner: String) throws {
        try db.writer.write { db in
            try db.execute(
                sql: "UPDATE messages SET leaseOwner = NULL, leaseUntil = NULL WHERE id = ? AND leaseOwner = ?",
                arguments: [id, owner])
        }
    }

    /// Adds one to `resumeCount` and returns the new value (nil when the message is gone).
    @discardableResult
    public func incrementResumeCount(_ id: String) throws -> Int? {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE messages SET resumeCount = resumeCount + 1 WHERE id = ?", arguments: [id])
            return try Int.fetchOne(db, sql: "SELECT resumeCount FROM messages WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Recovery

    /// Messages with work left: an in-flight status, or `ready` with a pending render request.
    /// Oldest first.
    public func unfinished() throws -> [MessageRow] {
        try db.writer.read { db in try MessageRow.fetchAll(db, sql: "SELECT * FROM messages WHERE \(Self.unfinishedSQL) ORDER BY createdAt, id") }
    }

    /// `unfinished()` minus those leased at `now`: what recovery may re-enqueue or fail.
    public func recoverable(now: Date) throws -> [MessageRow] {
        try db.writer.read { db in
            try MessageRow.fetchAll(
                db,
                sql: """
                    SELECT * FROM messages WHERE (\(Self.unfinishedSQL))
                    AND (leaseOwner IS NULL OR leaseUntil IS NULL OR leaseUntil <= ?) ORDER BY createdAt, id
                    """,
                arguments: [now.timeIntervalSince1970])
        }
    }

    /// Failed messages that still have their understand job attached (the server could not be
    /// reached, so the job may exist), not leased at `now`. Oldest first.
    public func failedWithUnderstandJob(now: Date) throws -> [MessageRow] {
        try db.writer.read { db in
            try MessageRow.fetchAll(
                db,
                sql: """
                    SELECT * FROM messages WHERE status = 'failed' AND understandJobId IS NOT NULL
                    AND (leaseOwner IS NULL OR leaseUntil IS NULL OR leaseUntil <= ?) ORDER BY createdAt, id
                    """,
                arguments: [now.timeIntervalSince1970])
        }
    }

    /// Messages with a render request waiting. Oldest first.
    public func pendingRenders() throws -> [MessageRow] {
        try db.writer.read { db in
            try MessageRow.fetchAll(db, sql: "SELECT * FROM messages WHERE pendingRenderJSON IS NOT NULL ORDER BY createdAt, id")
        }
    }

    static let unfinishedSQL =
        "status IN ('queued', 'extracting_audio', 'understanding') OR (status = 'ready' AND pendingRenderJSON IS NOT NULL)"

    // MARK: Fetch helpers (also used by observation)

    static func fetchMessage(_ db: Database, id: String) throws -> Message? {
        guard let row = try MessageRow.fetchOne(db, key: id) else { return nil }
        return try attachRenders(db, [row]).first
    }

    static func fetchSnapshot(_ db: Database, id: String) throws -> MessageSnapshot? {
        guard let row = try MessageRow.fetchOne(db, key: id) else { return nil }
        let renders = try fetchRenders(db, messageIds: [id])[id] ?? []
        return MessageSnapshot(
            message: row.message(renders: renders), renderPending: row.pendingRenderJSON != nil,
            inputPending: row.pendingInputPath != nil)
    }

    static func fetchList(_ db: Database, contactId: String?, limit: Int, before: MessageCursor?) throws -> [Message] {
        var conds: [String] = []
        var args: StatementArguments = []
        if let contactId {
            conds.append("contactId = ?")
            args += [contactId]
        }
        if let before {
            conds.append("(createdAt < ? OR (createdAt = ? AND id < ?))")
            args += [before.createdAt, before.createdAt, before.id]
        }
        let whereSQL = conds.isEmpty ? "" : "WHERE " + conds.joined(separator: " AND ")
        args += [min(max(limit, 1), 200)]
        let rows = try MessageRow.fetchAll(
            db, sql: "SELECT * FROM messages \(whereSQL) ORDER BY createdAt DESC, id DESC LIMIT ?", arguments: args)
        return try attachRenders(db, rows)
    }

    static func attachRenders(_ db: Database, _ rows: [MessageRow]) throws -> [Message] {
        let renders = try fetchRenders(db, messageIds: rows.map(\.id))
        return rows.map { $0.message(renders: renders[$0.id] ?? []) }
    }

    /// Renders grouped by message, oldest first. Rows that no longer decode are skipped.
    static func fetchRenders(_ db: Database, messageIds: [String]) throws -> [String: [Render]] {
        guard !messageIds.isEmpty else { return [:] }
        var out: [String: [Render]] = [:]
        // Chunked to stay under SQLite's variable limit.
        for start in stride(from: 0, to: messageIds.count, by: 500) {
            let chunk = Array(messageIds[start..<min(start + 500, messageIds.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT messageId, json FROM renders WHERE messageId IN (\(marks)) ORDER BY createdAt ASC, rowid ASC",
                arguments: StatementArguments(chunk))
            for r in rows {
                let mid: String = r["messageId"]
                if let render = StoreJSON.decode(Render.self, r["json"]) { out[mid, default: []].append(render) }
            }
        }
        return out
    }
}
