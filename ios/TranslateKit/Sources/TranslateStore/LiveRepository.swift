import Foundation
import GRDB
import TranslateCore

// Live conversations, on the phone only. A conversation is created with its first saved turn, so
// there are no empty ones. Each turn keeps what was heard, what it was interpreted as, its
// formality and its recording, which is everything a later review needs to send a chosen turn
// through the careful understand path: `LiveTurn.direction` and `LiveTurn.reviewInput` say how,
// and `setMessageId` links the turn to the message that review creates.

/// One live conversation.
public struct LiveConversation: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    /// The saved person it was with; nil for someone new (or a person deleted since).
    public var contactId: String?
    public var ownerLang: String
    public var otherLang: String
    /// Who the other person was for the prompts: the saved person at the time, or the quick
    /// choices made for someone new.
    public var person: LivePerson
    public var createdAt: String
    public var updatedAt: String
    /// Turns saved so far.
    public var turnCount: Int

    public init(
        id: String, contactId: String?, ownerLang: String, otherLang: String, person: LivePerson, createdAt: String,
        updatedAt: String, turnCount: Int = 0
    ) {
        self.id = id
        self.contactId = contactId
        self.ownerLang = ownerLang
        self.otherLang = otherLang
        self.person = person
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.turnCount = turnCount
    }
}

/// One turn of a live conversation.
public struct LiveTurn: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var conversationId: String
    /// 1, 2, 3... in the order spoken.
    public var seq: Int
    public var speaker: LiveSpeaker
    public var sourceLang: String
    public var targetLang: String
    /// The formality in effect for the turn (it applies to the owner's words).
    public var register: Register
    /// What was heard, in `sourceLang`.
    public var transcript: String
    /// What it was interpreted as, in `targetLang`.
    public var translation: String
    /// The recording (`MediaKind.liveAudio`); it may have been removed by the storage clean-up.
    public var audioMediaId: String?
    public var audioSeconds: Double?
    /// The message a review made from this turn, once there is one.
    public var messageId: String?
    public var createdAt: String

    public init(
        id: String, conversationId: String, seq: Int, speaker: LiveSpeaker, sourceLang: String, targetLang: String,
        register: Register, transcript: String, translation: String, audioMediaId: String? = nil, audioSeconds: Double? = nil,
        messageId: String? = nil, createdAt: String
    ) {
        self.id = id
        self.conversationId = conversationId
        self.seq = seq
        self.speaker = speaker
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.register = register
        self.transcript = transcript
        self.translation = translation
        self.audioMediaId = audioMediaId
        self.audioSeconds = audioSeconds
        self.messageId = messageId
        self.createdAt = createdAt
    }

    /// How the careful path would read this turn: the other person's words are a message to
    /// understand, the owner's are his own draft.
    public var direction: Direction { speaker == .other ? .understand : .reply }

    /// The turn as the context of the next one.
    public var context: LiveContextTurn {
        LiveContextTurn(speaker: speaker, transcript: transcript, translation: translation)
    }
}

/// A turn to save.
public struct NewLiveTurn: Sendable, Hashable {
    public var speaker: LiveSpeaker
    public var sourceLang: String
    public var targetLang: String
    public var register: Register
    public var transcript: String
    public var translation: String
    public var audioMediaId: String?
    public var audioSeconds: Double?

    public init(
        speaker: LiveSpeaker, sourceLang: String, targetLang: String, register: Register, transcript: String, translation: String,
        audioMediaId: String? = nil, audioSeconds: Double? = nil
    ) {
        self.speaker = speaker
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.register = register
        self.transcript = transcript
        self.translation = translation
        self.audioMediaId = audioMediaId
        self.audioSeconds = audioSeconds
    }
}

/// How a new conversation starts (saved with its first turn).
public struct NewLiveConversation: Sendable, Hashable {
    public var id: String
    public var contactId: String?
    public var ownerLang: String
    public var otherLang: String
    public var person: LivePerson

    public init(id: String = newStoreId(), contactId: String?, ownerLang: String, otherLang: String, person: LivePerson) {
        self.id = id
        self.contactId = contactId
        self.ownerLang = ownerLang
        self.otherLang = otherLang
        self.person = person
    }
}

public struct LiveRepository: Sendable {
    let db: AppDatabase

    /// Saves a turn, creating the conversation with its first turn. Returns the stored turn.
    @discardableResult
    public func addTurn(_ new: NewLiveTurn, to conversation: NewLiveConversation) throws -> LiveTurn {
        let now = db.nowString()
        guard let personJSON = StoreJSON.encode(conversation.person) else {
            throw StoreError(.invalid, "The conversation could not be saved.")
        }
        return try db.writer.write { db in
            let exists = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM liveConversations WHERE id = ?)", arguments: [conversation.id]) ?? false
            if exists {
                try db.execute(sql: "UPDATE liveConversations SET updatedAt = ? WHERE id = ?", arguments: [now, conversation.id])
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO liveConversations (id, contactId, ownerLang, otherLang, personJSON, createdAt, updatedAt)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        conversation.id, conversation.contactId, conversation.ownerLang, conversation.otherLang, personJSON, now, now,
                    ])
            }
            let seq =
                (try Int.fetchOne(db, sql: "SELECT MAX(seq) FROM liveTurns WHERE conversationId = ?", arguments: [conversation.id])
                    ?? 0) + 1
            let turn = LiveTurn(
                id: newStoreId(), conversationId: conversation.id, seq: seq, speaker: new.speaker, sourceLang: new.sourceLang,
                targetLang: new.targetLang, register: new.register, transcript: new.transcript, translation: new.translation,
                audioMediaId: new.audioMediaId, audioSeconds: new.audioSeconds, createdAt: now)
            try db.execute(
                sql: """
                    INSERT INTO liveTurns (id, conversationId, seq, speaker, sourceLang, targetLang, register, transcript,
                      translation, audioMediaId, audioSeconds, messageId, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                    """,
                arguments: [
                    turn.id, turn.conversationId, turn.seq, turn.speaker.rawValue, turn.sourceLang, turn.targetLang,
                    turn.register.rawValue, turn.transcript, turn.translation, turn.audioMediaId, turn.audioSeconds, turn.createdAt,
                ])
            return turn
        }
    }

    public func conversation(_ id: String) throws -> LiveConversation? {
        try db.writer.read { try Self.fetchConversations($0, id: id, contactId: nil, limit: 1).first }
    }

    /// Newest first, optionally only those with one person.
    public func conversations(contactId: String? = nil, limit: Int = 100) throws -> [LiveConversation] {
        try db.writer.read { try Self.fetchConversations($0, id: nil, contactId: contactId, limit: limit) }
    }

    /// A conversation's turns in the order spoken.
    public func turns(_ conversationId: String) throws -> [LiveTurn] {
        try db.writer.read { try Self.fetchTurns($0, conversationId: conversationId) }
    }

    public func turn(_ id: String) throws -> LiveTurn? {
        try db.writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM liveTurns WHERE id = ?", arguments: [id]).flatMap(Self.turn)
        }
    }

    /// The last `limit` turns as context for the next one, oldest first.
    public func context(_ conversationId: String, limit: Int = LiveLimits.maxContextTurns) throws -> [LiveContextTurn] {
        Array(try turns(conversationId).suffix(limit).map(\.context))
    }

    /// Links a turn to the message a review made from it.
    public func setMessageId(_ turnId: String, _ messageId: String?) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE liveTurns SET messageId = ? WHERE id = ?", arguments: [messageId, turnId])
            guard db.changesCount > 0 else { throw StoreError(.notFound, "Turn not found") }
        }
    }

    /// Deletes a conversation and its turns. Returns the turns' recordings, for
    /// `MediaStore.delete(ids:)`.
    @discardableResult
    public func delete(_ conversationId: String) throws -> [String] {
        try db.writer.write { db in
            let media = try String.fetchAll(
                db, sql: "SELECT audioMediaId FROM liveTurns WHERE conversationId = ? AND audioMediaId IS NOT NULL",
                arguments: [conversationId])
            try db.execute(sql: "DELETE FROM liveTurns WHERE conversationId = ?", arguments: [conversationId])
            try db.execute(sql: "DELETE FROM liveConversations WHERE id = ?", arguments: [conversationId])
            return media
        }
    }

    // MARK: Fetching

    static func fetchConversations(_ db: Database, id: String?, contactId: String?, limit: Int) throws -> [LiveConversation] {
        var filters: [String] = []
        var args: [(any DatabaseValueConvertible)?] = []
        if let id {
            filters.append("c.id = ?")
            args.append(id)
        }
        if let contactId {
            filters.append("c.contactId = ?")
            args.append(contactId)
        }
        args.append(max(1, min(limit, 500)))
        let sql = """
            SELECT c.*, (SELECT COUNT(*) FROM liveTurns t WHERE t.conversationId = c.id) AS turnCount
            FROM liveConversations c
            \(filters.isEmpty ? "" : "WHERE " + filters.joined(separator: " AND "))
            ORDER BY c.createdAt DESC, c.id DESC LIMIT ?
            """
        return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).compactMap { row in
            guard let person = StoreJSON.decode(LivePerson.self, row["personJSON"] as String) else { return nil }
            return LiveConversation(
                id: row["id"], contactId: row["contactId"], ownerLang: row["ownerLang"], otherLang: row["otherLang"], person: person,
                createdAt: row["createdAt"], updatedAt: row["updatedAt"], turnCount: row["turnCount"])
        }
    }

    static func fetchTurns(_ db: Database, conversationId: String) throws -> [LiveTurn] {
        try Row.fetchAll(db, sql: "SELECT * FROM liveTurns WHERE conversationId = ? ORDER BY seq", arguments: [conversationId])
            .compactMap(turn)
    }

    static func turn(_ row: Row) -> LiveTurn? {
        guard let speaker = LiveSpeaker(rawValue: row["speaker"] ?? ""), let register = Register(rawValue: row["register"] ?? "")
        else { return nil }
        return LiveTurn(
            id: row["id"], conversationId: row["conversationId"], seq: row["seq"], speaker: speaker, sourceLang: row["sourceLang"],
            targetLang: row["targetLang"], register: register, transcript: row["transcript"], translation: row["translation"],
            audioMediaId: row["audioMediaId"], audioSeconds: row["audioSeconds"], messageId: row["messageId"],
            createdAt: row["createdAt"])
    }
}

/// The live conversation's remembered choices: each half's voice switch and the voices.
public struct LivePreferences: Sendable, Hashable, Codable {
    /// The other person's half: speak the owner's words to them, translated.
    public var speakToOther: Bool
    /// The owner's half: speak the other person's words to the owner, translated.
    public var speakToOwner: Bool
    /// The ElevenLabs voice that speaks the owner's words; nil picks one from the catalog.
    public var ownerWordsVoiceId: String?
    public var ownerWordsVoiceName: String?
    /// The ElevenLabs voice that speaks the other person's words; nil picks one from the catalog.
    public var otherWordsVoiceId: String?
    public var otherWordsVoiceName: String?

    public static let defaults = LivePreferences(speakToOther: true, speakToOwner: true)

    public init(
        speakToOther: Bool, speakToOwner: Bool, ownerWordsVoiceId: String? = nil, ownerWordsVoiceName: String? = nil,
        otherWordsVoiceId: String? = nil, otherWordsVoiceName: String? = nil
    ) {
        self.speakToOther = speakToOther
        self.speakToOwner = speakToOwner
        self.ownerWordsVoiceId = ownerWordsVoiceId
        self.ownerWordsVoiceName = ownerWordsVoiceName
        self.otherWordsVoiceId = otherWordsVoiceId
        self.otherWordsVoiceName = otherWordsVoiceName
    }

    /// Missing keys take their defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.defaults
        speakToOther = try c.decodeIfPresent(Bool.self, forKey: .speakToOther) ?? d.speakToOther
        speakToOwner = try c.decodeIfPresent(Bool.self, forKey: .speakToOwner) ?? d.speakToOwner
        ownerWordsVoiceId = try c.decodeIfPresent(String.self, forKey: .ownerWordsVoiceId)
        ownerWordsVoiceName = try c.decodeIfPresent(String.self, forKey: .ownerWordsVoiceName)
        otherWordsVoiceId = try c.decodeIfPresent(String.self, forKey: .otherWordsVoiceId)
        otherWordsVoiceName = try c.decodeIfPresent(String.self, forKey: .otherWordsVoiceName)
    }

    /// Whether the half of `side` speaks the translations it shows.
    public func speaks(to side: LiveSpeaker) -> Bool { side == .owner ? speakToOwner : speakToOther }

    public mutating func setSpeaks(_ on: Bool, to side: LiveSpeaker) {
        if side == .owner { speakToOwner = on } else { speakToOther = on }
    }
}

public struct LivePreferencesRepository: Sendable {
    let db: AppDatabase

    public func get() throws -> LivePreferences {
        try db.writer.read(Self.fetch)
    }

    static func fetch(_ db: Database) throws -> LivePreferences {
        guard let json = try String.fetchOne(db, sql: "SELECT json FROM livePreferences WHERE id = 1") else { return .defaults }
        return StoreJSON.decode(LivePreferences.self, json) ?? .defaults
    }

    /// Reads, changes and stores the preferences in one transaction.
    @discardableResult
    public func update(_ change: (inout LivePreferences) -> Void) throws -> LivePreferences {
        try db.writer.write { db in
            var p = try Self.fetch(db)
            change(&p)
            for id in [p.ownerWordsVoiceId, p.otherWordsVoiceId].compactMap({ $0 })
            where !VoicePreferences.isValidElevenLabsVoiceId(id) {
                throw StoreError(.invalid, "Unknown ElevenLabs voice \"\(id)\".")
            }
            guard let json = StoreJSON.encode(p) else { throw StoreError(.invalid, "Preferences could not be encoded.") }
            try db.execute(
                sql: "INSERT INTO livePreferences (id, json) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
                arguments: [json])
            return p
        }
    }
}

extension AppDatabase {
    public var live: LiveRepository { LiveRepository(db: self) }
    public var livePreferences: LivePreferencesRepository { LivePreferencesRepository(db: self) }

    /// Live conversations, newest first (optionally with one person).
    public func observeLiveConversations(contactId: String? = nil, limit: Int = 100) -> AsyncValueObservation<[LiveConversation]> {
        observe { try LiveRepository.fetchConversations($0, id: nil, contactId: contactId, limit: limit) }
    }

    /// A conversation's turns.
    public func observeLiveTurns(_ conversationId: String) -> AsyncValueObservation<[LiveTurn]> {
        observe { try LiveRepository.fetchTurns($0, conversationId: conversationId) }
    }

    public func observeLivePreferences() -> AsyncValueObservation<LivePreferences> {
        observe(LivePreferencesRepository.fetch)
    }
}
