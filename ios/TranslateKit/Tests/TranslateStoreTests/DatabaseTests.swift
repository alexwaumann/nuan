import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct DatabaseTests {
    @Test func grdbLinks() throws {
        #expect(try !TranslateStoreModule.sqliteVersion().isEmpty)
    }

    @Test func migratesFromEmpty() throws {
        let db = try AppDatabase.inMemory()
        #expect(try db.hasCompletedMigrations())
        let tables = try db.writer.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'grdb%' AND name NOT LIKE 'sqlite%' ORDER BY name") }
        #expect(tables == [
            "contacts", "liveConversations", "livePreferences", "liveTurns", "media", "messages", "renders", "settings",
            "voicePreferences",
        ])
        let cols = try db.writer.read { try $0.columns(in: "messages").map(\.name) }
        #expect(cols == [
            "id", "contactId", "direction", "sourceLang", "targetLang", "inputKind", "inputText", "audioMediaId",
            "pendingInputPath", "status", "error", "intentJSON", "intentEdited", "pendingRenderJSON", "leaseOwner",
            "leaseUntil", "resumeCount", "createdAt", "updatedAt", "understandJobId", "renderJobId",
        ])
        #expect(!cols.contains("connectorId"))
    }

    @Test func poolOnDiskIsWALAndReopens() throws {
        let env = try TempEnv()
        let mode = try env.db.writer.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        #expect(mode == "wal")
        #expect(FileManager.default.fileExists(atPath: env.paths.database.path(percentEncoded: false)))
        try env.db.contacts.create(Sample.contactInput())
        // Opening again (migrations already applied) sees the data.
        let again = try env.otherProcess()
        #expect(try again.hasCompletedMigrations())
        #expect(try again.contacts.list().count == 1)
    }

    @Test func configuration() {
        let c = AppDatabase.configuration()
        #expect(c.observesSuspensionNotifications)
        if case .timeout(let t) = c.busyMode { #expect(t == 5) } else { Issue.record("busy mode is not a timeout") }
    }

    // AppDatabase.suspend()/resume() post GRDB's process-wide notifications; exercising them here
    // would interrupt the other tests running in parallel, so only the configuration is checked.

    // MARK: Paths

    @Test func pathsLayoutAndBackupFlags() throws {
        let env = try TempEnv()
        let p = env.paths
        #expect(p.root.path().hasSuffix("/Library/Application%20Support/Nuan/") || p.root.path(percentEncoded: false).hasSuffix("/Library/Application Support/Nuan/"))
        #expect(p.database.lastPathComponent == "app.db")
        #expect(p.mediaSource.path(percentEncoded: false).hasSuffix("Nuan/Media/source/"))
        #expect(p.mediaAudio.path(percentEncoded: false).hasSuffix("Nuan/Media/audio/"))
        #expect(p.mediaCards.path(percentEncoded: false).hasSuffix("Nuan/Media/cards/"))
        let expected: [URL: Bool] = [
            p.root: false, p.media: false, p.mediaSource: false, p.mediaAudio: false,
            p.mediaCards: true, p.inbox: true, p.tmp: true, p.voiceSamples: true,
        ]
        for (url, excluded) in expected {
            var isDir: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDir) && isDir.boolValue)
            var u = url
            u.removeAllCachedResourceValues()
            let v = try u.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(v.isExcludedFromBackup == excluded, "\(url.lastPathComponent)")
        }
        // Idempotent.
        try p.prepare()
        #if os(iOS)
        let attrs = try FileManager.default.attributesOfItem(atPath: p.inbox.path(percentEncoded: false))
        let protection = attrs[.protectionKey] as? FileProtectionType
        #if targetEnvironment(simulator)
        // The simulator's file system has no data protection classes and reports none.
        #expect(protection == nil || protection == .completeUntilFirstUserAuthentication)
        #else
        #expect(protection == .completeUntilFirstUserAuthentication)
        #endif
        #endif
    }

    @Test func relativePaths() throws {
        let env = try TempEnv()
        let p = env.paths
        let inbox = p.newInboxURL(ext: "mov")
        #expect(inbox.pathExtension == "mov")
        #expect(inbox.deletingLastPathComponent().lastPathComponent == "Inbox")
        let rel = try #require(p.relativePath(of: inbox))
        #expect(rel.hasPrefix("Inbox/") && rel.hasSuffix(".mov"))
        #expect(p.url(forRelativePath: rel).standardizedFileURL == inbox.standardizedFileURL)
        // A restored container at a different location resolves the same relative path.
        let moved = AppPaths(container: URL(filePath: "/tmp/elsewhere"))
        #expect(moved.url(forRelativePath: rel).path(percentEncoded: false).hasPrefix(moved.root.path(percentEncoded: false)))
        #expect(p.relativePath(of: URL(filePath: "/etc/hosts")) == nil)
        #expect(p.newTmpURL(ext: "json").deletingLastPathComponent().lastPathComponent == "Tmp")
        #expect(newStoreId().count == 20)
    }

    // MARK: Change pings

    @Test func localCommitsPing() async throws {
        let db = try AppDatabase.inMemory()
        let (pings, task) = collect(db.changes())
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(50))
        try db.contacts.create(Sample.contactInput())
        #expect(try await eventually { pings.count >= 1 })
        #expect(pings.values.allSatisfy { $0 == .local })
        // A read-only access or a write that changes nothing does not ping.
        let before = pings.count
        _ = try db.contacts.list()
        try await db.writer.write { try $0.execute(sql: "UPDATE contacts SET json = json WHERE id = 'none'") }
        try await Task.sleep(for: .milliseconds(150))
        #expect(pings.count == before)
    }

    @Test func otherProcessCommitsPingAndRefreshObservers() async throws {
        let env = try TempEnv()
        let other = try env.otherProcess()
        let (pings, pingTask) = collect(env.db.changes())
        let (contacts, obsTask) = collect(env.db.observeContacts())
        let (otherPings, otherTask) = collect(other.changes())
        defer { pingTask.cancel(); obsTask.cancel(); otherTask.cancel() }
        #expect(try await eventually { contacts.count == 1 })
        #expect(contacts.values.first == [])

        // A write in the "other process" reaches this one through the Darwin ping.
        try other.contacts.create(Sample.contactInput("Nok"))
        #expect(try await eventually { pings.values.contains(.external) })
        #expect(try await eventually { contacts.last?.map(\.name) == ["Nok"] })
        #expect(otherPings.values.contains(.local))

        // Our own commits do not come back as external pings (data_version is unchanged).
        let externalBefore = pings.values.filter { $0 == .external }.count
        try env.db.contacts.create(Sample.contactInput("Ploy"))
        #expect(try await eventually { pings.values.filter { $0 == .local }.count >= 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(pings.values.filter { $0 == .external }.count == externalBefore)
        #expect(try await eventually { otherPings.values.contains(.external) })
    }

    @Test func checkForExternalChangesIsIdempotent() throws {
        let env = try TempEnv()
        let other = try AppDatabase.open(paths: env.paths, darwinName: nil)
        #expect(env.db.checkForExternalChanges() == false)
        try other.contacts.create(Sample.contactInput())
        #expect(env.db.checkForExternalChanges() == true)
        #expect(env.db.checkForExternalChanges() == false)
    }
}
