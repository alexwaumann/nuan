import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct HostedJobsMigrationTests {
    /// A database from the bring-your-own-key versions (v1 + v2) opens with the job id columns,
    /// keeps its messages, and loses the model overrides table.
    @Test func migratesAV2Database() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jobs-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "app.db")
        do {
            let old = try DatabasePool(path: url.path(percentEncoded: false))
            try Schema.migrator.migrate(old, upTo: "v2-voicePreferences")
            try old.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO messages (id, direction, sourceLang, targetLang, inputKind, inputText, status, createdAt, updatedAt)
                        VALUES ('m1', 'understand', 'th', 'en', 'text', 'คิดถึง', 'understanding', '2026-01-01T00:00:00.000Z', '2026-01-01T00:00:00.000Z')
                        """)
                try db.execute(sql: "INSERT INTO modelOverrides (id, tts) VALUES (1, 'tts-x')")
                try db.execute(sql: "INSERT INTO voicePreferences (id, provider, elevenLabsModel) VALUES (1, 'gemini', 'eleven_v3')")
            }
            try old.close()
        }
        let db = try AppDatabase.open(at: url, darwinName: nil)
        #expect(try db.hasCompletedMigrations())
        let row = try #require(try db.messages.row("m1"))
        #expect(row.understandJobId == nil)
        #expect(row.renderJobId == nil)
        #expect(row.inputText == "คิดถึง")
        #expect(try !db.writer.read { try $0.tableExists("modelOverrides") })
        #expect(try db.voicePreferences.get() == .defaults)
    }

    @Test func jobIdsPersistAndACompletedRenderClearsItsJob() throws {
        let db = try AppDatabase.inMemory()
        let m = try db.messages.create(
            NewMessage(contactId: nil, direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .text, inputText: "hi"))
        try db.messages.update(m.id) {
            $0.understandJobId = "u-1"
            $0.renderJobId = "r-1"
            $0.pendingRender = RenderRequest(targetLang: "th", tone: .auto)
        }
        #expect(try db.messages.row(m.id)?.understandJobId == "u-1")
        try db.messages.completeRender(Sample.render(messageId: m.id, createdAt: Timestamp.now()))
        let row = try #require(try db.messages.row(m.id))
        #expect(row.renderJobId == nil)
        #expect(row.pendingRenderJSON == nil)
        #expect(row.understandJobId == "u-1")
    }

    @Test func consentIsRecordedPerVersion() throws {
        let paths = AppPaths.temporary()
        try paths.prepare()
        #expect(Consent.version(in: paths) == nil)
        #expect(!Consent.isCurrent(in: paths))
        try Data("1".utf8).write(to: paths.root.appending(path: "consent"))
        #expect(!Consent.isCurrent(in: paths), "consent to the bring-your-own-key wording does not count")
        try Consent.record(in: paths)
        #expect(Consent.isCurrent(in: paths))
        Consent.clear(in: paths)
        #expect(!Consent.isCurrent(in: paths))
    }

    @Test func removingLegacyKeysNeverThrows() {
        // On the Mac test host there is no entitlement and nothing stored: nothing to remove.
        #expect(LegacyAPIKeys.removeAll(accessGroup: "nope.group") >= 0)
    }
}
