import Foundation
import GRDB
import Synchronization
import Testing
import TranslateCore
@testable import TranslateStore

@Suite struct LeaseTests {
    @Test func claimRenewReleaseAndExpiry() throws {
        let db = try AppDatabase.inMemory()
        let m = try db.messages.create(Sample.newMessage())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(try db.messages.claim(m.id, owner: "app", now: t0))
        let row = try #require(try db.messages.row(m.id))
        #expect(row.leaseOwner == "app" && row.leaseUntil == t0.timeIntervalSince1970 + 30)
        #expect(row.isLeased(at: t0.addingTimeInterval(29)) && !row.isLeased(at: t0.addingTimeInterval(30)))

        // Held: nobody else can claim it, not even the same owner again.
        #expect(try !db.messages.claim(m.id, owner: "ext:1", now: t0.addingTimeInterval(10)))
        #expect(try !db.messages.claim(m.id, owner: "app", now: t0.addingTimeInterval(10)))

        // Renewal every 10 s keeps it.
        #expect(try db.messages.renew(m.id, owner: "app", now: t0.addingTimeInterval(20)))
        #expect(try !db.messages.claim(m.id, owner: "ext:1", now: t0.addingTimeInterval(35)))
        #expect(try !db.messages.renew(m.id, owner: "ext:1", now: t0.addingTimeInterval(35)))

        // Expired (20 + 30 = 50): another process takes it, and the old owner can no longer renew.
        #expect(try db.messages.claim(m.id, owner: "ext:1", now: t0.addingTimeInterval(50)))
        #expect(try !db.messages.renew(m.id, owner: "app", now: t0.addingTimeInterval(51)))
        #expect(try db.messages.row(m.id)?.leaseOwner == "ext:1")

        // Release only by the holder.
        try db.messages.release(m.id, owner: "app")
        #expect(try db.messages.row(m.id)?.leaseOwner == "ext:1")
        try db.messages.release(m.id, owner: "ext:1")
        let released = try #require(try db.messages.row(m.id))
        #expect(released.leaseOwner == nil && released.leaseUntil == nil)
        #expect(try db.messages.claim(m.id, owner: "app", now: t0.addingTimeInterval(52)))

        #expect(try !db.messages.claim("missing", owner: "app", now: t0))
    }

    @Test func updateDoesNotDropALease() throws {
        let db = try AppDatabase.inMemory()
        let m = try db.messages.create(Sample.newMessage())
        let now = Date()
        #expect(try db.messages.claim(m.id, owner: "app", now: now))
        try db.messages.update(m.id) { $0.status = .understanding }
        #expect(try db.messages.row(m.id)?.isLeased(at: now) == true)
    }

    /// Two pools on one file (two processes) claim the same messages at the same moment:
    /// exactly one wins each message.
    @Test func twoPoolRace() async throws {
        let env = try TempEnv()
        let a = env.db
        let b = try env.otherProcess()
        let ids = try (0..<40).map { i in try a.messages.create(Sample.newMessage(text: "m\(i)")).id }
        let now = Date()

        let winsA = Mutex<Set<String>>([])
        let winsB = Mutex<Set<String>>([])
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                for _ in 0..<3 {
                    group.addTask { if (try? a.messages.claim(id, owner: "app", now: now)) == true { _ = winsA.withLock { $0.insert(id) } } }
                    group.addTask { if (try? b.messages.claim(id, owner: "ext:x", now: now)) == true { _ = winsB.withLock { $0.insert(id) } } }
                }
            }
        }
        let wa = winsA.withLock { $0 }
        let wb = winsB.withLock { $0 }
        #expect(wa.intersection(wb).isEmpty)
        #expect(wa.union(wb) == Set(ids))
        // Each row's owner matches the winner, and exactly one UPDATE succeeded per message.
        for id in ids {
            let owner = try a.messages.row(id)?.leaseOwner
            #expect(owner == (wa.contains(id) ? "app" : "ext:x"))
        }
        // After expiry the loser can take over.
        let id = ids[0]
        let loser = wa.contains(id) ? b : a
        let loserName = wa.contains(id) ? "ext:x" : "app"
        #expect(try !loser.messages.claim(id, owner: loserName, now: now.addingTimeInterval(29)))
        #expect(try loser.messages.claim(id, owner: loserName, now: now.addingTimeInterval(30)))
    }

    /// Repeated claim + renew + release cycles from both pools never leave two owners.
    @Test func twoPoolRaceWithReleases() async throws {
        let env = try TempEnv()
        let a = env.db
        let b = try env.otherProcess()
        let id = try a.messages.create(Sample.newMessage()).id
        let holders = Mutex(0)
        let maxHolders = Mutex(0)
        let rounds = Mutex(0)
        await withTaskGroup(of: Void.self) { group in
            for (pool, owner) in [(a, "app"), (b, "ext:y")] {
                group.addTask {
                    for _ in 0..<50 {
                        guard (try? pool.messages.claim(id, owner: owner, now: Date())) == true else { continue }
                        let h = holders.withLock { $0 += 1; return $0 }
                        maxHolders.withLock { $0 = max($0, h) }
                        rounds.withLock { $0 += 1 }
                        _ = try? pool.messages.renew(id, owner: owner, now: Date())
                        holders.withLock { $0 -= 1 }
                        try? pool.messages.release(id, owner: owner)
                    }
                }
            }
        }
        #expect(maxHolders.withLock { $0 } == 1)
        #expect(rounds.withLock { $0 } > 0)
    }
}
