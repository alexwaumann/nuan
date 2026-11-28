import Foundation
import GRDB
import TranslateCore

/// App settings, one JSON row (server `getSettings` / `saveSettings` and the settings route).
public struct SettingsRepository: Sendable {
    let db: AppDatabase

    /// The stored settings merged over the defaults; `Settings.defaults` when there is no row or the
    /// row no longer decodes.
    public func get() throws -> Settings {
        try db.writer.read(Self.fetch)
    }

    static func fetch(_ db: Database) throws -> Settings {
        guard let json = try String.fetchOne(db, sql: "SELECT json FROM settings WHERE id = 1") else { return .defaults }
        return StoreJSON.decode(Settings.self, json) ?? .defaults
    }

    /// Validates (`validate`) and stores `settings`. Returns what was stored.
    @discardableResult
    public func save(_ settings: Settings) throws -> Settings {
        try Self.validate(settings)
        guard let json = StoreJSON.encode(settings) else { throw StoreError(.invalid, "Settings could not be encoded.") }
        try db.writer.write { db in
            try db.execute(
                sql: "INSERT INTO settings (id, json) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
                arguments: [json])
        }
        return settings
    }

    /// Reads, changes and stores the settings in one transaction (server PUT /api/settings:
    /// a partial update merged over the current values, then validated).
    @discardableResult
    public func update(_ change: (inout Settings) -> Void) throws -> Settings {
        try db.writer.write { db in
            var s = try Self.fetch(db)
            change(&s)
            try Self.validate(s)
            guard let json = StoreJSON.encode(s) else { throw StoreError(.invalid, "Settings could not be encoded.") }
            try db.execute(
                sql: "INSERT INTO settings (id, json) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
                arguments: [json])
            return s
        }
    }

    /// The settings route's checks: supported languages, a known voice, `retentionDays >= 0`.
    /// Throws `StoreError(.invalid, ...)` with the server's wording.
    public static func validate(_ s: Settings) throws {
        for code in [s.ownerLang, s.otherLang] {
            if code.count < 2 { throw StoreError(.invalid, "Language codes need at least 2 characters.") }
            do { _ = try Languages.require(code) } catch { throw StoreError(.invalid, error.message) }
        }
        if !Voices.isKnown(s.voice) { throw StoreError(.invalid, "Unknown voice \"\(s.voice)\".") }
        if s.retentionDays < 0 { throw StoreError(.invalid, "retentionDays must be 0 or more.") }
    }
}

/// Gemini model overrides (Settings > Advanced > Models), one row.
public struct ModelOverridesRepository: Sendable {
    let db: AppDatabase

    public func get() throws -> ModelOverrides {
        try db.writer.read(Self.fetch)
    }

    static func fetch(_ db: Database) throws -> ModelOverrides {
        guard let row = try Row.fetchOne(db, sql: "SELECT reasoning, reasoningSmart, tts FROM modelOverrides WHERE id = 1")
        else { return .none }
        return ModelOverrides(reasoning: row["reasoning"], reasoningSmart: row["reasoningSmart"], tts: row["tts"])
    }

    /// Stores the overrides (blank strings become nil). Returns what was stored.
    @discardableResult
    public func save(_ overrides: ModelOverrides) throws -> ModelOverrides {
        let o = overrides.normalized
        try db.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO modelOverrides (id, reasoning, reasoningSmart, tts) VALUES (1, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET reasoning = excluded.reasoning,
                      reasoningSmart = excluded.reasoningSmart, tts = excluded.tts
                    """,
                arguments: [o.reasoning, o.reasoningSmart, o.tts])
        }
        return o
    }
}

/// Voice provider, ElevenLabs voice and model (Settings > Voice), one row.
public struct VoicePreferencesRepository: Sendable {
    let db: AppDatabase

    /// The stored preferences; `.defaults` (Gemini) when there is no row. An unknown provider
    /// reads as Gemini.
    public func get() throws -> VoicePreferences {
        try db.writer.read(Self.fetch)
    }

    static func fetch(_ db: Database) throws -> VoicePreferences {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT provider, elevenLabsVoiceId, elevenLabsVoiceName, elevenLabsModel FROM voicePreferences WHERE id = 1")
        else { return .defaults }
        return VoicePreferences(
            provider: VoiceProvider(rawValue: row["provider"] ?? "") ?? .gemini, elevenLabsVoiceId: row["elevenLabsVoiceId"],
            elevenLabsVoiceName: row["elevenLabsVoiceName"], elevenLabsModel: row["elevenLabsModel"])
    }

    /// Validates and stores the preferences (blank strings become nil). Returns what was stored.
    @discardableResult
    public func save(_ preferences: VoicePreferences) throws -> VoicePreferences {
        try db.writer.write { db in try Self.store(db, preferences) }
    }

    /// Reads, changes and stores the preferences in one transaction.
    @discardableResult
    public func update(_ change: (inout VoicePreferences) -> Void) throws -> VoicePreferences {
        try db.writer.write { db in
            var p = try Self.fetch(db)
            change(&p)
            return try Self.store(db, p)
        }
    }

    /// Throws `StoreError(.invalid, ...)` for a malformed voice or model id.
    public static func validate(_ p: VoicePreferences) throws {
        if let id = p.elevenLabsVoiceId, !VoicePreferences.isValidElevenLabsVoiceId(id) {
            throw StoreError(.invalid, "Unknown ElevenLabs voice \"\(id)\".")
        }
        if let model = p.elevenLabsModel, !VoicePreferences.isValidModelId(model) {
            throw StoreError(.invalid, "\"\(model)\" isn't a model id.")
        }
    }

    private static func store(_ db: Database, _ preferences: VoicePreferences) throws -> VoicePreferences {
        let p = preferences.normalized
        try validate(p)
        try db.execute(
            sql: """
                INSERT INTO voicePreferences (id, provider, elevenLabsVoiceId, elevenLabsVoiceName, elevenLabsModel)
                VALUES (1, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET provider = excluded.provider,
                  elevenLabsVoiceId = excluded.elevenLabsVoiceId, elevenLabsVoiceName = excluded.elevenLabsVoiceName,
                  elevenLabsModel = excluded.elevenLabsModel
                """,
            arguments: [p.provider.rawValue, p.elevenLabsVoiceId, p.elevenLabsVoiceName, p.elevenLabsModel])
        return p
    }
}
