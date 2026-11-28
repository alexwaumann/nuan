import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct SettingsTests {
    @Test func defaultsWhenUnset() throws {
        let db = try AppDatabase.inMemory()
        #expect(try db.settings.get() == Settings.defaults)
    }

    @Test func saveAndUpdate() throws {
        let db = try AppDatabase.inMemory()
        var s = Settings.defaults
        s.confirmIntentFirst = true
        try db.settings.save(s)
        #expect(try db.settings.get().confirmIntentFirst == true)
        let u = try db.settings.update { $0.retentionDays = 3 }
        #expect(u.retentionDays == 3 && u.confirmIntentFirst)
        #expect(try db.settings.get() == u)
    }

    /// Server "settings partial update + validation".
    @Test func validationWording() throws {
        let db = try AppDatabase.inMemory()
        #expect(throws: StoreError(.invalid, "Unknown voice \"Nope\".")) { try db.settings.update { $0.voice = "Nope" } }
        #expect(throws: StoreError(.invalid, "Unsupported language \"xx\". Supported: en, th")) {
            try db.settings.update { $0.ownerLang = "xx" }
        }
        #expect(throws: StoreError.self) { try db.settings.update { $0.retentionDays = -1 } }
        // Nothing was stored by the failed updates.
        #expect(try db.settings.get() == Settings.defaults)
        // Region tags of supported languages pass.
        #expect(try db.settings.update { $0.otherLang = "th-TH" }.otherLang == "th-TH")
    }

    @Test func fallsBackToDefaultsWhenUnreadable() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { try $0.execute(sql: "INSERT INTO settings (id, json) VALUES (1, 'not json')") }
        #expect(try db.settings.get() == Settings.defaults)
        try db.writer.write { try $0.execute(sql: "UPDATE settings SET json = '{\"retentionDays\": -4}' WHERE id = 1") }
        #expect(try db.settings.get() == Settings.defaults)
        // Saving over an unreadable row works.
        #expect(try db.settings.update { $0.retentionDays = 2 }.retentionDays == 2)
    }

    /// Server "old contact and settings rows load with the new defaults and drop defaultTone".
    @Test func oldRowsLoadWithNewDefaults() throws {
        let db = try AppDatabase.inMemory()
        let oldSettings = #"{"ownerLang":"en","otherLang":"th","ownerGender":"male","defaultRegister":"polite","defaultTone":"playful","voice":"Achird","confirmIntentFirst":false,"retentionDays":3}"#
        let oldContact = #"{"name":"Nok","lang":"th","gender":"female","relativeAge":"peer","relationship":"friend","defaultRegister":"polite","defaultTone":"affectionate","notes":""}"#
        try db.writer.write { db in
            try db.execute(sql: "INSERT INTO settings (id, json) VALUES (1, ?)", arguments: [oldSettings])
            try db.execute(sql: "INSERT INTO contacts (id, json, createdAt) VALUES ('old1', ?, '2026-01-01T00:00:00.000Z')", arguments: [oldContact])
        }
        let s = try db.settings.get()
        #expect(s.defaultRegister == .polite && s.defaultWantAudio == true && s.retentionDays == 3)

        let contacts = try db.contacts.list()
        #expect(contacts == [Contact(
            id: "old1", name: "Nok", lang: "th", gender: .female, relativeAge: .peer, relationship: "friend", origin: "",
            defaultRegister: .polite, defaultWantAudio: true, notes: "")])

        let upd = try db.contacts.update("old1") { $0.origin = "Udon Thani" }
        #expect(upd.origin == "Udon Thani" && upd.defaultWantAudio && upd.defaultRegister == .polite)
        let raw = try db.writer.read { try String.fetchOne($0, sql: "SELECT json FROM contacts WHERE id = 'old1'")! }
        #expect(!raw.contains("defaultTone"))
        #expect(raw.contains("\"origin\":\"Udon Thani\"") && raw.contains("\"defaultWantAudio\":true"))

        try db.settings.update { $0.retentionDays = 5 }
        let rawSettings = try db.writer.read { try String.fetchOne($0, sql: "SELECT json FROM settings WHERE id = 1")! }
        #expect(!rawSettings.contains("defaultTone"))
        #expect(rawSettings.contains("\"retentionDays\":5") && rawSettings.contains("\"defaultWantAudio\":true"))
    }

    @Test func modelOverrides() throws {
        let db = try AppDatabase.inMemory()
        #expect(try db.modelOverrides.get() == .none)
        let saved = try db.modelOverrides.save(ModelOverrides(reasoning: " gemini-x ", reasoningSmart: "", tts: nil))
        #expect(saved == ModelOverrides(reasoning: "gemini-x"))
        #expect(try db.modelOverrides.get() == ModelOverrides(reasoning: "gemini-x"))
        try db.modelOverrides.save(ModelOverrides(tts: "tts-2"))
        #expect(try db.modelOverrides.get() == ModelOverrides(tts: "tts-2"))
        // Separate from Settings.
        #expect(try db.settings.get() == Settings.defaults)
    }

    @Test func observeSettings() async throws {
        let db = try AppDatabase.inMemory()
        let (values, task) = collect(db.observeSettings())
        defer { task.cancel() }
        #expect(try await eventually { values.count == 1 })
        try db.settings.update { $0.voice = "Kore" }
        #expect(try await eventually { values.last?.voice == "Kore" })
        // Contacts changes do not produce a duplicate settings value.
        try db.contacts.create(Sample.contactInput())
        try await Task.sleep(for: .milliseconds(100))
        #expect(values.count == 2)
    }
}

@Suite struct ContactTests {
    /// Server "contacts CRUD ... delete" (store side).
    @Test func crud() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        let c = try db.contacts.create(Sample.contactInput("Mew"))
        #expect(c.id.count == 20 && c.name == "Mew")
        let upd = try db.contacts.update(c.id) { $0.notes = "likes cats" }
        #expect(upd.id == c.id && upd.name == "Mew" && upd.notes == "likes cats")
        #expect(try db.contacts.get(c.id) == upd)

        var input = upd.input
        input.name = "Mew Mew"
        #expect(try db.contacts.update(c.id, input).name == "Mew Mew")

        #expect(throws: StoreError(.notFound, "Contact not found")) { try db.contacts.update("nope") { $0.notes = "" } }
        #expect(throws: StoreError(.invalid, "Unsupported language \"xx\". Supported: en, th")) {
            try db.contacts.create(Sample.contactInput("X", lang: "xx"))
        }
        #expect(throws: StoreError.self) { try db.contacts.update(c.id) { $0.lang = "zz" } }
        #expect(try db.contacts.get(c.id)?.lang == "th")

        try db.contacts.delete(c.id)
        #expect(try db.contacts.get(c.id) == nil)
        #expect(throws: StoreError(.notFound, "Contact not found")) { try db.contacts.delete(c.id) }
    }

    @Test func sortedByCreatedAtAscending() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        let b = try db.contacts.create(Sample.contactInput("B"))
        clock.advance(-60)
        let a = try db.contacts.create(Sample.contactInput("A"))
        clock.advance(120)
        let c = try db.contacts.create(Sample.contactInput("C"))
        let d = try db.contacts.create(Sample.contactInput("D"))  // same createdAt as C: insertion order
        #expect(try db.contacts.list().map(\.id) == [a.id, b.id, c.id, d.id])
    }

    @Test func deletingAContactKeepsItsMessages() throws {
        let db = try AppDatabase.inMemory()
        let c = try db.contacts.create(Sample.contactInput())
        let m = try db.messages.create(Sample.newMessage(contactId: c.id))
        try db.contacts.delete(c.id)
        let kept = try #require(try db.messages.get(m.id))
        #expect(kept.contactId == nil)
        #expect(try db.messages.list(contactId: c.id).isEmpty)
    }

    @Test func lastUsed() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        #expect(try db.contacts.lastUsedId() == nil)
        let a = try db.contacts.create(Sample.contactInput("A"))
        let b = try db.contacts.create(Sample.contactInput("B"))
        try db.messages.create(Sample.newMessage(contactId: a.id))
        clock.advance(1)
        try db.messages.create(Sample.newMessage(contactId: b.id))
        #expect(try db.contacts.lastUsedId() == b.id)
        #expect(try db.contacts.lastUsed()?.name == "B")
        // The most recent message without a person means no default (web Compose).
        clock.advance(1)
        try db.messages.create(Sample.newMessage(contactId: nil))
        #expect(try db.contacts.lastUsedId() == nil)
        clock.advance(1)
        try db.messages.create(Sample.newMessage(contactId: a.id))
        #expect(try db.contacts.lastUsedId() == a.id)
        try db.contacts.delete(a.id)
        #expect(try db.contacts.lastUsedId() == nil)
    }

    @Test func unreadableRowIsSkipped() throws {
        let db = try AppDatabase.inMemory()
        try db.contacts.create(Sample.contactInput())
        try db.writer.write { try $0.execute(sql: "INSERT INTO contacts (id, json, createdAt) VALUES ('bad', '{}', '2026-01-01T00:00:00.000Z')") }
        #expect(try db.contacts.list().count == 1)
        #expect(try db.contacts.get("bad") == nil)
    }

    @Test func observeContacts() async throws {
        let db = try AppDatabase.inMemory()
        let (values, task) = collect(db.observeContacts())
        defer { task.cancel() }
        #expect(try await eventually { values.count == 1 })
        let c = try db.contacts.create(Sample.contactInput())
        #expect(try await eventually { values.last?.map(\.id) == [c.id] })
        try db.contacts.delete(c.id)
        #expect(try await eventually { values.last == [] })
    }
}
