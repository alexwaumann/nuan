import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct MessageTests {
    @Test func createGetUpdateDelete() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        var new = Sample.newMessage(direction: .reply, text: "I had fun")
        new.pendingInputPath = "Inbox/abc.mov"
        new.pendingRender = RenderRequest(targetLang: "th", tone: .auto)
        let m = try db.messages.create(new)
        #expect(m.status == .queued && m.intent == nil && !m.intentEdited && m.renders.isEmpty)
        #expect(m.createdAt == Timestamp.string(from: clock.now))
        #expect(m.direction == .reply && m.inputKind == .text && m.inputText == "I had fun")

        let row = try #require(try db.messages.row(m.id))
        #expect(row.pendingInputPath == "Inbox/abc.mov")
        #expect(row.pendingRender == RenderRequest(targetLang: "th", tone: .auto))
        #expect(row.resumeCount == 0 && row.leaseOwner == nil)

        clock.advance(5)
        let updated = try db.messages.update(m.id) { r in
            r.status = .ready
            r.intent = Sample.intent()
            r.intentEdited = true
            r.audioMediaId = "media1"
            r.pendingInputPath = nil
            r.error = nil
        }
        #expect(updated.updatedAt == Timestamp.string(from: clock.now))
        let got = try #require(try db.messages.get(m.id))
        #expect(got.status == .ready && got.intent == Sample.intent() && got.intentEdited && got.audioMediaId == "media1")
        #expect(got.createdAt == m.createdAt)

        let snap = try #require(try db.messages.snapshot(m.id))
        #expect(snap.renderPending && !snap.inputPending)
        try db.messages.setPendingRender(m.id, nil)
        #expect(try db.messages.snapshot(m.id)?.renderPending == false)

        // Error path: status failed with a message.
        try db.messages.update(m.id) { $0.status = .failed; $0.error = "Boom" }
        #expect(try db.messages.get(m.id)?.error == "Boom")

        try db.messages.insertRender(Sample.render(messageId: m.id, createdAt: Timestamp.now()))
        #expect(try db.messages.delete(m.id))
        #expect(try db.messages.get(m.id) == nil)
        #expect(try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM renders") } == 0)
        #expect(try db.messages.delete(m.id) == false)
        #expect(throws: StoreError(.notFound, "Message not found")) { try db.messages.update(m.id) { $0.status = .ready } }
    }

    @Test func invalidStoredIntentReadsAsNil() throws {
        let db = try AppDatabase.inMemory()
        let m = try db.messages.create(Sample.newMessage())
        try db.writer.write { try $0.execute(sql: "UPDATE messages SET intentJSON = '{\"gist\": 1}' WHERE id = ?", arguments: [m.id]) }
        #expect(try db.messages.get(m.id)?.intent == nil)
    }

    @Test func rendersOldestFirstAndCompleteRenderIsAtomic() throws {
        let db = try AppDatabase.inMemory()
        var new = Sample.newMessage(direction: .reply)
        new.pendingRender = RenderRequest(targetLang: "th", tone: .tone(.warm), wantAudio: true)
        let m = try db.messages.create(new)
        let r2 = Sample.render(messageId: m.id, id: "r2", createdAt: "2026-01-01T00:00:02.000Z", audio: "a2", card: "c2")
        let r1 = Sample.render(messageId: m.id, id: "r1", createdAt: "2026-01-01T00:00:01.000Z")
        try db.messages.completeRender(r2)
        #expect(try db.messages.row(m.id)?.pendingRenderJSON == nil)
        try db.messages.insertRender(r1)
        #expect(try db.messages.renders(for: m.id) == [r1, r2])
        #expect(try db.messages.get(m.id)?.renders.map(\.id) == ["r1", "r2"])
        // The JSON round trip keeps every field.
        #expect(try db.messages.renders(for: m.id).last == r2)
        // A duplicate render id fails and leaves the pending request in place.
        try db.messages.setPendingRender(m.id, RenderRequest(targetLang: "th", tone: .auto))
        #expect(throws: (any Error).self) { try db.messages.completeRender(r1) }
        #expect(try db.messages.row(m.id)?.pendingRender != nil)
    }

    @Test func paginationWithEqualTimestamps() throws {
        let db = try AppDatabase.inMemory()
        let t1 = "2026-01-01T00:00:01.000Z"
        let t2 = "2026-01-01T00:00:02.000Z"
        // Five messages share t2, two have t1, one has t3.
        let ids = ["a", "b", "c", "d", "e"]
        for id in ids.shuffled() { try db.messages.create(Sample.newMessage(createdAt: t2, id: id)) }
        try db.messages.create(Sample.newMessage(createdAt: t1, id: "y"))
        try db.messages.create(Sample.newMessage(createdAt: t1, id: "z"))
        try db.messages.create(Sample.newMessage(createdAt: "2026-01-01T00:00:03.000Z", id: "new"))

        let all = try db.messages.list(limit: 200).map(\.id)
        #expect(all == ["new", "e", "d", "c", "b", "a", "z", "y"])

        var pages: [[String]] = []
        var cursor: MessageCursor?
        repeat {
            let page = try db.messages.list(limit: 3, before: cursor)
            if page.isEmpty { break }
            pages.append(page.map(\.id))
            cursor = page.last.map(MessageCursor.init)
        } while true
        #expect(pages == [["new", "e", "d"], ["c", "b", "a"], ["z", "y"]])

        // Stable when new messages arrive between pages.
        try db.messages.create(Sample.newMessage(createdAt: "2026-01-01T00:00:04.000Z", id: "newer"))
        #expect(try db.messages.list(limit: 3, before: MessageCursor(createdAt: t2, id: "d")).map(\.id) == ["c", "b", "a"])
        // Cursor as a message id (server `before=<id>`); unknown id = no cursor.
        #expect(try db.messages.list(limit: 2, beforeId: "c").map(\.id) == ["b", "a"])
        #expect(try db.messages.list(limit: 1, beforeId: "nope").map(\.id) == ["newer"])
        // Limit clamp 1...200.
        #expect(try db.messages.list(limit: 0).count == 1)
        #expect(try db.messages.list(limit: 10_000).count == 9)
        #expect(try db.messages.list().count == 9)
    }

    @Test func contactFilter() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        let c = try db.contacts.create(Sample.contactInput())
        let mine = try db.messages.create(Sample.newMessage(contactId: c.id, direction: .reply))
        clock.advance(1)
        try db.messages.create(Sample.newMessage(text: "other"))
        let list = try db.messages.list(contactId: c.id)
        #expect(list.map(\.id) == [mine.id])
        #expect(try db.messages.list().count == 2)
        #expect(try db.messages.list(contactId: c.id, before: MessageCursor(mine)).isEmpty)
    }

    @Test func recentWithContact() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        let c = try db.contacts.create(Sample.contactInput())
        var ids: [String] = []
        for i in 0..<6 {
            clock.advance(1)
            let m = try db.messages.create(Sample.newMessage(contactId: c.id, text: "m\(i)"))
            if i != 2 { try db.messages.update(m.id) { $0.intent = Sample.intent("g\(i)") } }  // m2 has no intent
            ids.append(m.id)
        }
        clock.advance(1)
        try db.messages.create(Sample.newMessage(contactId: nil, text: "unrelated"))
        let current = ids[5]
        // Server: newest n+1 rows, drop the current one and those without an intent, keep n, oldest first.
        let h = try db.messages.recentWithContact(c.id, excluding: current, limit: 3)
        #expect(h.map(\.inputText) == ["m3", "m4"])
        let h2 = try db.messages.recentWithContact(c.id, excluding: "none", limit: 3)
        #expect(h2.map(\.inputText) == ["m3", "m4", "m5"])
        let h3 = try db.messages.recentWithContact(c.id, excluding: current, limit: 10)
        #expect(h3.map(\.inputText) == ["m0", "m1", "m3", "m4"])
        #expect(try db.messages.recentWithContact("nobody", excluding: current, limit: 3).isEmpty)
    }

    @Test func recoveryQueries() throws {
        let clock = TestClock()
        let db = try AppDatabase.inMemory(clock: clock.closure)
        func make(_ status: MessageStatus, pending: Bool = false) throws -> String {
            clock.advance(1)
            let m = try db.messages.create(Sample.newMessage())
            try db.messages.update(m.id) {
                $0.status = status
                if pending { $0.pendingRender = RenderRequest(targetLang: "th", tone: .auto) }
            }
            return m.id
        }
        let queued = try make(.queued)
        let extracting = try make(.extractingAudio)
        let understanding = try make(.understanding)
        let readyPending = try make(.ready, pending: true)
        _ = try make(.ready)
        _ = try make(.failed)
        #expect(try db.messages.unfinished().map(\.id) == [queued, extracting, understanding, readyPending])
        #expect(try db.messages.pendingRenders().map(\.id) == [readyPending])

        let now = clock.now
        #expect(try db.messages.claim(extracting, owner: "app", now: now))
        #expect(try db.messages.recoverable(now: now).map(\.id) == [queued, understanding, readyPending])
        #expect(try db.messages.recoverable(now: now.addingTimeInterval(31)).map(\.id) == [queued, extracting, understanding, readyPending])

        #expect(try db.messages.incrementResumeCount(queued) == 1)
        #expect(try db.messages.incrementResumeCount(queued) == 2)
        #expect(try db.messages.row(queued)?.resumeCount == 2)
        #expect(try db.messages.incrementResumeCount("gone") == nil)
    }

    @Test func observeMessageAndHistory() async throws {
        let db = try AppDatabase.inMemory()
        let m = try db.messages.create(Sample.newMessage())
        let (snaps, t1) = collect(db.observeMessage(m.id))
        let (history, t2) = collect(db.observeHistory())
        defer { t1.cancel(); t2.cancel() }
        #expect(try await eventually { snaps.count == 1 && history.count == 1 })
        #expect(snaps.values.first??.message.status == .queued)

        try db.messages.update(m.id) { $0.status = .understanding }
        #expect(try await eventually { snaps.last??.message.status == .understanding })
        try db.messages.update(m.id) { $0.status = .ready; $0.intent = Sample.intent() }
        try db.messages.insertRender(Sample.render(messageId: m.id, createdAt: Timestamp.now()))
        #expect(try await eventually { snaps.last??.message.renders.count == 1 })
        #expect(try await eventually { history.last?.first?.renders.count == 1 })

        let other = try db.messages.create(Sample.newMessage(createdAt: "2099-01-01T00:00:00.000Z"))
        #expect(try await eventually { history.last?.map(\.id) == [other.id, m.id] })

        try db.messages.delete(m.id)
        #expect(try await eventually { snaps.last == .some(nil) })
        #expect(try await eventually { history.last?.map(\.id) == [other.id] })
    }

    @Test func observeHistoryWithContactFilter() async throws {
        let db = try AppDatabase.inMemory()
        let c = try db.contacts.create(Sample.contactInput())
        let (history, task) = collect(db.observeHistory(contactId: c.id))
        defer { task.cancel() }
        #expect(try await eventually { history.count == 1 })
        try db.messages.create(Sample.newMessage())
        let m = try db.messages.create(Sample.newMessage(contactId: c.id))
        #expect(try await eventually { history.last?.map(\.id) == [m.id] })
    }
}
