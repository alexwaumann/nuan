import Foundation
import Testing
@testable import TranslateStore

@Suite struct ReplyHandoffTests {
    private func paths() throws -> AppPaths {
        let paths = AppPaths.temporary()
        try paths.prepare()
        return paths
    }

    @Test func takeReturnsTheMessageOnce() throws {
        let paths = try paths()
        #expect(ReplyHandoff.take(from: paths) == nil)
        try ReplyHandoff.leave(messageId: "m1", in: paths)
        try ReplyHandoff.leave(messageId: "m2", in: paths)
        #expect(ReplyHandoff.take(from: paths) == "m2")
        #expect(ReplyHandoff.take(from: paths) == nil)
    }

    @Test func anOldNoteIsDroppedAndRemoved() throws {
        let paths = try paths()
        let left = Date(timeIntervalSince1970: 1_000_000)
        try ReplyHandoff.leave(messageId: "m1", in: paths, now: left)
        #expect(ReplyHandoff.take(from: paths, now: left.addingTimeInterval(ReplyHandoff.maxAge + 1)) == nil)
        #expect(ReplyHandoff.take(from: paths, now: left) == nil)

        try ReplyHandoff.leave(messageId: "m1", in: paths, now: left)
        #expect(ReplyHandoff.take(from: paths, now: left.addingTimeInterval(ReplyHandoff.maxAge)) == "m1")
    }
}
