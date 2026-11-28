import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct MediaStoreTests {
    private func write(_ a: MediaStore.Allocation, _ text: String) throws {
        try Data(text.utf8).write(to: a.url)
    }

    @Test func allocateRegisterResolveDelete() throws {
        let env = try TempEnv()
        let media = env.media
        let src = media.allocate(.sourceAudio, ext: "m4a")
        let audio = media.allocate(.renderAudio, ext: "m4a")
        let card = media.allocate(.renderCard, ext: "mp4")
        #expect(src.relativePath == "source/\(src.id).m4a")
        #expect(audio.relativePath == "audio/\(audio.id).m4a")
        #expect(card.relativePath == "cards/\(card.id).mp4")
        #expect(src.url.deletingLastPathComponent().standardizedFileURL == env.paths.mediaSource.standardizedFileURL)
        #expect(card.url.deletingLastPathComponent().standardizedFileURL == env.paths.mediaCards.standardizedFileURL)
        // Nothing is resolvable before it is registered.
        #expect(try media.resolve(src.id) == nil)

        try write(src, "source")
        try write(audio, "audio!")
        try write(card, "card")
        let row = try media.register(src, messageId: "m1")
        #expect(row.file == src.relativePath && row.mime == "audio/mp4" && row.kind == .sourceAudio && row.size == 6)
        #expect(row.createdAt == Timestamp.string(from: env.clock.now) && row.purgedAt == nil)
        try media.register(audio, messageId: "m1")
        try media.register(card, messageId: "m1")
        #expect(try media.resolve(card.id)?.mime == "video/mp4")

        let r = try #require(try media.resolve(audio.id))
        #expect(r.size == 6 && r.kind == .renderAudio && r.url.standardizedFileURL == audio.url.standardizedFileURL)
        // The stored path is relative: no absolute container path in the row.
        let stored = try env.db.writer.read { try String.fetchOne($0, sql: "SELECT file FROM media WHERE id = ?", arguments: [audio.id]) }
        #expect(stored == "audio/\(audio.id).m4a")

        // A file missing on disk does not resolve.
        try FileManager.default.removeItem(at: src.url)
        #expect(try media.resolve(src.id) == nil)

        // Other messages' media is untouched by a delete.
        let keep = media.allocate(.sourceAudio, ext: "m4a")
        try write(keep, "keep")
        try media.register(keep, messageId: "m2")

        try media.deleteForMessage("m1")
        #expect(!FileManager.default.fileExists(atPath: audio.url.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: card.url.path(percentEncoded: false)))
        #expect(try env.db.mediaRows.forMessage("m1").isEmpty)
        #expect(try media.resolve(keep.id) != nil)
        #expect(MediaStore.mime(forExtension: "wav") == "audio/wav")
        #expect(MediaStore.mime(forExtension: "bin") == "application/octet-stream")
        #expect(throws: (any Error).self) { try media.register(media.allocate(.renderAudio, ext: "m4a"), messageId: nil) }
    }

    @Test func restoredContainerStillResolves() throws {
        let env = try TempEnv()
        let a = env.media.allocate(.renderAudio, ext: "m4a")
        try write(a, "x")
        try env.media.register(a, messageId: "m1")
        // Copy the whole container elsewhere (a restore onto a new phone).
        let moved = AppPaths.temporary()
        defer { try? FileManager.default.removeItem(at: moved.container) }
        try FileManager.default.createDirectory(at: moved.container.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: env.paths.container, to: moved.container)
        let db2 = try AppDatabase.open(paths: moved, darwinName: nil)
        let resolved = try #require(try MediaStore(paths: moved, db: db2).resolve(a.id))
        #expect(resolved.url.path(percentEncoded: false).hasPrefix(moved.root.path(percentEncoded: false)))
    }

    /// Server "retention sweep: removes old media files but keeps rows, never touches fresh ones;
    /// 0 keeps forever".
    @Test func retentionSweep() throws {
        let env = try TempEnv()
        let media = env.media
        let oldF = media.allocate(.sourceAudio, ext: "m4a")
        try write(oldF, "old")
        try media.register(oldF, messageId: "m1")
        let newF = media.allocate(.sourceAudio, ext: "m4a")
        try write(newF, "new")
        try media.register(newF, messageId: "m1")
        let tenDays = env.clock.now.addingTimeInterval(10 * 86_400)
        // Pretend the "new" file was created right before the sweep time.
        try env.db.writer.write {
            try $0.execute(
                sql: "UPDATE media SET createdAt = ? WHERE id = ?",
                arguments: [Timestamp.string(from: tenDays.addingTimeInterval(-1)), newF.id])
        }
        // Text stays.
        let msg = try env.db.messages.create(Sample.newMessage(text: "keep me"))

        #expect(try media.sweep(retentionDays: 0, now: tenDays) == 0)
        #expect(FileManager.default.fileExists(atPath: oldF.url.path(percentEncoded: false)))

        #expect(try media.sweep(retentionDays: 7, now: tenDays) == 1)
        #expect(!FileManager.default.fileExists(atPath: oldF.url.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: newF.url.path(percentEncoded: false)))
        #expect(try media.resolve(oldF.id) == nil)
        #expect(try env.db.mediaRows.get(oldF.id)?.purgedAt != nil)
        #expect(try env.db.messages.get(msg.id)?.inputText == "keep me")
        // Already purged rows are not counted again.
        #expect(try media.sweep(retentionDays: 7, now: tenDays) == 0)
    }

    @Test func sweepClearsOldInboxAndTmpButNotPendingInput() throws {
        let env = try TempEnv()
        let fm = FileManager.default
        let now = Date()
        func file(_ url: URL, age: TimeInterval) throws -> URL {
            try Data("x".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path(percentEncoded: false))
            return url
        }
        let oldInbox = try file(env.paths.newInboxURL(ext: "mov"), age: 7 * 3600)
        let freshInbox = try file(env.paths.newInboxURL(ext: "mov"), age: 5 * 3600)
        let oldTmp = try file(env.paths.newTmpURL(ext: "json"), age: 6 * 3600 + 5)
        let freshTmp = try file(env.paths.newTmpURL(ext: "json"), age: 60)
        let oldDir = env.paths.tmp.appending(path: "dir", directoryHint: .isDirectory)
        try fm.createDirectory(at: oldDir, withIntermediateDirectories: true)
        _ = try file(oldDir.appending(path: "inner"), age: 7 * 3600)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7 * 3600)], ofItemAtPath: oldDir.path(percentEncoded: false))
        // An old Inbox file a message still waits to ingest stays.
        let pending = try file(env.paths.newInboxURL(ext: "m4a"), age: 8 * 3600)
        var new = Sample.newMessage()
        new.pendingInputPath = env.paths.relativePath(of: pending)
        try env.db.messages.create(new)

        // Runs even when retention keeps all media.
        #expect(try env.media.sweep(retentionDays: 0, now: now) == 0)
        func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path(percentEncoded: false)) }
        #expect(!exists(oldInbox))
        #expect(exists(freshInbox))
        #expect(!exists(oldTmp))
        #expect(exists(freshTmp))
        #expect(!exists(oldDir))
        #expect(exists(pending))
    }

    @Test func cardMissingButAudioPresent() throws {
        let env = try TempEnv()
        let media = env.media
        let audio = media.allocate(.renderAudio, ext: "m4a")
        let card = media.allocate(.renderCard, ext: "mp4")
        try write(audio, "audio")
        try write(card, "card")
        try media.register(audio, messageId: "m1")
        try media.register(card, messageId: "m1")
        let render = Sample.render(messageId: "m1", createdAt: Timestamp.now(), audio: audio.id, card: card.id)

        guard case .present(let p) = try media.cardState(for: render) else { Issue.record("expected present"); return }
        #expect(p.id == card.id)

        // Cards are not backed up: after a restore the file is gone, the row and the audio are not.
        try FileManager.default.removeItem(at: card.url)
        guard case .missing(let a, let target) = try media.cardState(for: render) else { Issue.record("expected missing"); return }
        #expect(a.id == audio.id)
        #expect(target.id == card.id && target.relativePath == card.relativePath && target.kind == .renderCard)
        let createdBefore = try env.db.mediaRows.get(card.id)?.createdAt

        // Rebuild: write to the target and register again; same id, original createdAt.
        env.clock.advance(3600)
        try write(target, "rebuilt card")
        let row = try media.register(target, messageId: "m1")
        #expect(row.size == 12 && row.createdAt == createdBefore)
        guard case .present = try media.cardState(for: render) else { Issue.record("expected present after rebuild"); return }

        // Audio gone too: nothing to rebuild from.
        try FileManager.default.removeItem(at: card.url)
        try FileManager.default.removeItem(at: audio.url)
        #expect(try media.cardState(for: render) == .none)
        // No audio requested.
        #expect(try media.cardState(for: Sample.render(messageId: "m1", createdAt: Timestamp.now())) == .none)
    }

    @Test func rebuildingAPurgedCardClearsPurgedAt() throws {
        let env = try TempEnv()
        let card = env.media.allocate(.renderCard, ext: "mp4")
        try write(card, "c")
        try env.media.register(card, messageId: "m1")
        try env.db.mediaRows.markPurged(card.id)
        #expect(try env.media.resolve(card.id) == nil)
        try env.media.register(card, messageId: "m1")
        #expect(try env.media.resolve(card.id) != nil)
    }
}
