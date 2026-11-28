import Foundation
import GRDB
import TranslateCore

/// People (server contacts routes and `Store` contact methods). Stored as JSON blobs without the
/// id; rows written before newer fields existed load with `Contact.fieldDefaults`.
public struct ContactRepository: Sendable {
    let db: AppDatabase

    /// All contacts, oldest first (insertion order breaks ties).
    public func list() throws -> [Contact] {
        try db.writer.read(Self.fetchAll)
    }

    static func fetchAll(_ db: Database) throws -> [Contact] {
        try Row.fetchAll(db, sql: "SELECT id, json FROM contacts ORDER BY createdAt ASC, rowid ASC")
            .compactMap { parse(id: $0["id"], json: $0["json"]) }
    }

    public func get(_ id: String) throws -> Contact? {
        try db.writer.read { try Self.fetchOne($0, id: id) }
    }

    static func fetchOne(_ db: Database, id: String) throws -> Contact? {
        guard let json = try String.fetchOne(db, sql: "SELECT json FROM contacts WHERE id = ?", arguments: [id])
        else { return nil }
        return parse(id: id, json: json)
    }

    /// Creates a contact. Throws `.invalid` for an unsupported language (server wording).
    @discardableResult
    public func create(_ input: ContactInput, id: String? = nil) throws -> Contact {
        try Self.validate(input)
        let contact = Contact(id: id ?? newStoreId(), input)
        let json = try Self.encode(input)
        let now = db.nowString()
        try db.writer.write { db in
            try db.execute(
                sql: "INSERT INTO contacts (id, json, createdAt) VALUES (?, ?, ?)", arguments: [contact.id, json, now])
        }
        return contact
    }

    /// Replaces a contact's fields. Throws `.notFound` ("Contact not found") or `.invalid`.
    @discardableResult
    public func update(_ id: String, _ input: ContactInput) throws -> Contact {
        try update(id) { $0 = input }
    }

    /// Reads, changes and stores a contact in one transaction (server PUT with a partial body).
    @discardableResult
    public func update(_ id: String, _ change: (inout ContactInput) -> Void) throws -> Contact {
        try db.writer.write { db in
            guard let existing = try Self.fetchOne(db, id: id) else { throw StoreError(.notFound, "Contact not found") }
            var input = existing.input
            change(&input)
            try Self.validate(input)
            try db.execute(sql: "UPDATE contacts SET json = ? WHERE id = ?", arguments: [try Self.encode(input), id])
            return Contact(id: id, input)
        }
    }

    /// Deletes a contact; its messages stay and lose the link (server `deleteContact`).
    /// Throws `.notFound` when there is no such contact.
    public func delete(_ id: String) throws {
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM contacts WHERE id = ?", arguments: [id])
            guard db.changesCount > 0 else { throw StoreError(.notFound, "Contact not found") }
            try db.execute(sql: "UPDATE messages SET contactId = NULL WHERE contactId = ?", arguments: [id])
        }
    }

    /// The person of the most recent message, when there is one and they still exist (the compose
    /// screen and the share extension default to them; web Compose).
    public func lastUsedId() throws -> String? {
        try db.writer.read { db in
            try String.fetchOne(
                db,
                sql: """
                    SELECT m.contactId FROM messages m JOIN contacts c ON c.id = m.contactId
                    WHERE m.id = (SELECT id FROM messages ORDER BY createdAt DESC, id DESC LIMIT 1)
                    """)
        }
    }

    /// The contact `lastUsedId()` names.
    public func lastUsed() throws -> Contact? {
        guard let id = try lastUsedId() else { return nil }
        return try get(id)
    }

    // MARK: Helpers

    static func validate(_ input: ContactInput) throws {
        do { _ = try Languages.require(input.lang) } catch { throw StoreError(.invalid, error.message) }
    }

    static func encode(_ input: ContactInput) throws -> String {
        guard let json = StoreJSON.encode(input) else { throw StoreError(.invalid, "Contact could not be encoded.") }
        return json
    }

    /// Stored JSON -> Contact (server `parseContact`); nil when the row no longer decodes.
    static func parse(id: String, json: String) -> Contact? {
        StoreJSON.decode(ContactInput.self, json).map { Contact(id: id, $0) }
    }
}
