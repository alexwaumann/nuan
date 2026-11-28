import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct VoicePreferencesTests {
    @Test func defaultsToGeminiAndPersists() throws {
        let db = try AppDatabase.inMemory()
        #expect(try db.voicePreferences.get() == .defaults)
        #expect(VoicePreferences.defaults.provider == .gemini)
        let saved = try db.voicePreferences.save(
            VoicePreferences(
                provider: .elevenLabs, elevenLabsVoiceId: " CwhRBWXzGAHq8TQ4Fs17 ",
                elevenLabsVoiceName: "Roger - Laid-Back, Casual, Resonant", elevenLabsModel: "  "))
        #expect(saved.elevenLabsVoiceId == "CwhRBWXzGAHq8TQ4Fs17")
        #expect(saved.elevenLabsModel == nil)
        #expect(try db.voicePreferences.get() == saved)
        let updated = try db.voicePreferences.update { $0.elevenLabsModel = "eleven_v3" }
        #expect(updated.provider == .elevenLabs)
        #expect(try db.voicePreferences.get().elevenLabsModel == "eleven_v3")
        // Separate from Settings and the Gemini model overrides; Settings JSON is untouched.
        #expect(try db.settings.get() == Settings.defaults)
        #expect(try db.modelOverrides.get() == .none)
        let settingsRows = try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings") }
        #expect(settingsRows == 0)
    }

    @Test func rejectsMalformedIds() throws {
        let db = try AppDatabase.inMemory()
        #expect(throws: StoreError.self) {
            try db.voicePreferences.save(VoicePreferences(provider: .elevenLabs, elevenLabsVoiceId: "../v1/user"))
        }
        #expect(throws: StoreError.self) {
            try db.voicePreferences.save(VoicePreferences(elevenLabsModel: "eleven v4; drop"))
        }
        #expect(try db.voicePreferences.get() == .defaults)
        // The Gemini voice stays strict, as before.
        #expect(throws: StoreError.self) { try db.settings.update { $0.voice = "CwhRBWXzGAHq8TQ4Fs17" } }
    }

    @Test func unknownProviderReadsAsGemini() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { try $0.execute(sql: "INSERT INTO voicePreferences (id, provider) VALUES (1, 'somethingNew')") }
        #expect(try db.voicePreferences.get().provider == .gemini)
    }

    @Test func migratesADatabaseFromBeforeVoicePreferences() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "vp-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "app.db")
        do {
            let old = try DatabasePool(path: url.path(percentEncoded: false))
            try Schema.migrator.migrate(old, upTo: "v1")
            try old.write { db in
                try db.execute(sql: "INSERT INTO settings (id, json) VALUES (1, ?)", arguments: [#"{"voice":"Kore"}"#])
                try db.execute(sql: "INSERT INTO modelOverrides (id, tts) VALUES (1, 'tts-x')")
            }
            let hasTable = try old.read { try $0.tableExists("voicePreferences") }
            #expect(!hasTable)
            try old.close()
        }
        let db = try AppDatabase.open(at: url, darwinName: nil)
        #expect(try db.hasCompletedMigrations())
        #expect(try db.voicePreferences.get() == .defaults)
        #expect(try db.settings.get().voice == "Kore")
        #expect(try db.modelOverrides.get().tts == "tts-x")
        try db.voicePreferences.update { $0.provider = .elevenLabs }
        #expect(try db.voicePreferences.get().provider == .elevenLabs)
    }

    @Test func observeVoicePreferences() async throws {
        let db = try AppDatabase.inMemory()
        let (values, task) = collect(db.observeVoicePreferences())
        defer { task.cancel() }
        #expect(try await eventually { values.count == 1 })
        try db.voicePreferences.update { $0.provider = .elevenLabs }
        #expect(try await eventually { values.last?.provider == .elevenLabs })
    }

    @Test func secondKeychainItemIsSeparate() {
        let gemini = KeychainStore(accessGroup: "G")
        let eleven = KeychainStore.elevenLabs(accessGroup: "G")
        #expect(eleven.service == "Between.ElevenLabsAPIKey")
        #expect(eleven.account == "elevenlabs")
        #expect(eleven.accessGroup == gemini.accessGroup)
        #expect(eleven.service != gemini.service)
    }
}
