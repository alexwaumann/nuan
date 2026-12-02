import Foundation
import GRDB
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct LiveStoreTests {
    static let fah = LivePerson(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend")

    static func turn(_ speaker: LiveSpeaker, _ transcript: String, _ translation: String, audio: String? = nil) -> NewLiveTurn {
        NewLiveTurn(
            speaker: speaker, sourceLang: speaker == .owner ? "en" : "th", targetLang: speaker == .owner ? "th" : "en",
            register: .casual, transcript: transcript, translation: translation, audioMediaId: audio, audioSeconds: audio == nil ? nil : 2.5)
    }

    @Test func aConversationIsSavedWithItsFirstTurnAndKeepsItsOrder() throws {
        let env = try TempEnv()
        let contact = try env.db.contacts.create(
            ContactInput(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend", defaultRegister: .casual))
        let start = NewLiveConversation(contactId: contact.id, ownerLang: "en", otherLang: "th", person: LivePerson(contact))
        #expect(try env.db.live.conversations().isEmpty, "nothing until the first turn")

        let first = try env.db.live.addTurn(Self.turn(.owner, "Let's eat", "ไปกินข้าวกันนะ"), to: start)
        env.clock.advance(5)
        let second = try env.db.live.addTurn(Self.turn(.other, "หิวยัง", "Hungry yet?"), to: start)
        #expect(first.seq == 1 && second.seq == 2)
        #expect(first.direction == .reply && second.direction == .understand)

        let conversations = try env.db.live.conversations()
        #expect(conversations.count == 1)
        let c = try #require(conversations.first)
        #expect(c.id == start.id && c.contactId == contact.id && c.turnCount == 2)
        #expect(c.person == Self.fah)
        #expect(c.updatedAt > c.createdAt)
        #expect(try env.db.live.turns(c.id).map(\.transcript) == ["Let's eat", "หิวยัง"])
        #expect(try env.db.live.conversations(contactId: contact.id).count == 1)
        #expect(try env.db.live.conversations(contactId: "someone-else").isEmpty)
        #expect(try env.db.live.context(c.id) == [
            LiveContextTurn(speaker: .owner, transcript: "Let's eat", translation: "ไปกินข้าวกันนะ"),
            LiveContextTurn(speaker: .other, transcript: "หิวยัง", translation: "Hungry yet?"),
        ])
    }

    @Test func contextIsTheLastFewTurns() throws {
        let env = try TempEnv()
        let start = NewLiveConversation(contactId: nil, ownerLang: "en", otherLang: "th", person: LivePerson(lang: "th", gender: .neutral, relativeAge: .unknown))
        for i in 1...9 { try env.db.live.addTurn(Self.turn(i % 2 == 0 ? .other : .owner, "t\(i)", "x\(i)"), to: start) }
        #expect(try env.db.live.context(start.id).map(\.transcript) == ["t4", "t5", "t6", "t7", "t8", "t9"])
    }

    @Test func aReviewCanLinkATurnToItsMessage() throws {
        let env = try TempEnv()
        let start = NewLiveConversation(contactId: nil, ownerLang: "en", otherLang: "th", person: Self.fah)
        let t = try env.db.live.addTurn(Self.turn(.other, "หิวยัง", "Hungry yet?"), to: start)
        try env.db.live.setMessageId(t.id, "msg-1")
        #expect(try env.db.live.turn(t.id)?.messageId == "msg-1")
        #expect(throws: StoreError.self) { try env.db.live.setMessageId("nope", "msg-1") }
    }

    @Test func deletingAConversationRemovesItsTurnsAndRecordings() throws {
        let env = try TempEnv()
        let a = env.media.allocate(.liveAudio, ext: "m4a")
        try Data("m4a".utf8).write(to: a.url)
        try env.media.register(a, messageId: nil)
        #expect(a.url.path.contains("/Media/live/"))
        let start = NewLiveConversation(contactId: nil, ownerLang: "en", otherLang: "th", person: Self.fah)
        try env.db.live.addTurn(Self.turn(.owner, "Let's eat", "ไปกินข้าวกันนะ", audio: a.id), to: start)
        let ids = try env.db.live.delete(start.id)
        #expect(ids == [a.id])
        try env.media.delete(ids: ids)
        #expect(!FileManager.default.fileExists(atPath: a.url.path))
        #expect(try env.db.mediaRows.get(a.id) == nil)
        #expect(try env.db.live.conversations().isEmpty)
        #expect(try env.db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM liveTurns") } == 0)
    }

    @Test func deletingThePersonKeepsTheirConversations() throws {
        let env = try TempEnv()
        let contact = try env.db.contacts.create(
            ContactInput(name: "Fah", lang: "th", gender: .female, relativeAge: .peer, defaultRegister: .casual))
        let start = NewLiveConversation(contactId: contact.id, ownerLang: "en", otherLang: "th", person: LivePerson(contact))
        try env.db.live.addTurn(Self.turn(.owner, "hi", "สวัสดี"), to: start)
        try env.db.contacts.delete(contact.id)
        let c = try #require(try env.db.live.conversations().first)
        #expect(c.contactId == nil && c.person.name == "Fah")
    }

    @Test func voiceSwitchesAndVoicesAreRemembered() throws {
        let env = try TempEnv()
        #expect(try env.db.livePreferences.get() == .defaults)
        try env.db.livePreferences.update {
            $0.setSpeaks(false, to: .owner)
            $0.ownerWordsVoiceId = "CwhRBWXzGAHq8TQ4Fs17"
            $0.ownerWordsVoiceName = "Roger"
        }
        let other = try env.otherProcess()
        let p = try other.livePreferences.get()
        #expect(!p.speaks(to: .owner) && p.speaks(to: .other))
        #expect(p.ownerWordsVoiceId == "CwhRBWXzGAHq8TQ4Fs17")
        #expect(throws: StoreError.self) { try env.db.livePreferences.update { $0.otherWordsVoiceId = "not a voice" } }
        // Older or partial JSON reads with defaults.
        try env.db.writer.write { try $0.execute(sql: #"UPDATE livePreferences SET json = '{"speakToOwner":false}'"#) }
        #expect(try env.db.livePreferences.get() == LivePreferences(speakToOther: true, speakToOwner: false))
    }

    @Test func liveRecordingsFollowTheStorageCleanUp() throws {
        let env = try TempEnv()
        let a = env.media.allocate(.liveAudio, ext: "m4a")
        try Data("m4a".utf8).write(to: a.url)
        try env.media.register(a, messageId: nil)
        env.clock.advance(8 * 86_400)
        #expect(try env.media.sweep(retentionDays: 7, now: env.clock.now) == 1)
        #expect(try env.media.resolve(a.id) == nil)
    }
}
