import Foundation
import GRDB
import Synchronization
import Testing
import TranslateCore
@testable import TranslateStore

/// A settable clock for repositories.
final class TestClock: Sendable {
    private let value: Mutex<Date>
    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) { value = Mutex(date) }
    var now: Date { value.withLock { $0 } }
    func set(_ d: Date) { value.withLock { $0 = d } }
    func advance(_ s: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(s) } }
    var closure: @Sendable () -> Date { { [self] in self.now } }
}

/// A prepared temp container plus a pool on its database file. Removes the folder on deinit.
final class TempEnv: @unchecked Sendable {
    let paths: AppPaths
    let clock = TestClock()
    let darwinName: String
    let db: AppDatabase

    init() throws {
        paths = AppPaths.temporary()
        try paths.prepare()
        darwinName = "test.between.\(UUID().uuidString).db-changed"
        db = try AppDatabase.open(paths: paths, darwinName: darwinName, clock: clock.closure)
    }

    /// A second, independent pool on the same file (stands in for the other process).
    func otherProcess() throws -> AppDatabase {
        try AppDatabase.open(paths: paths, darwinName: darwinName, clock: clock.closure)
    }

    var media: MediaStore { MediaStore(paths: paths, db: db) }

    deinit { try? FileManager.default.removeItem(at: paths.container) }
}

enum Sample {
    static func contactInput(_ name: String = "Mew", lang: String = "th") -> ContactInput {
        ContactInput(
            name: name, lang: lang, gender: .female, relativeAge: .younger, relationship: "friend", origin: "",
            defaultRegister: .intimate, defaultWantAudio: true, notes: "")
    }

    static func intent(_ gist: String = "Hello") -> Intent {
        Intent(
            sourceLang: "th", transcript: "สวัสดี", gist: gist,
            emotion: .init(primary: "warm", intensity: 1, evidence: "greeting"),
            stance: .init(register: .casual, directness: .direct, sincerity: .literal),
            literalTranslation: "hello", speakerGender: .female, suggestedTone: .warm, confidence: 0.9)
    }

    static func newMessage(
        contactId: String? = nil, direction: Direction = .understand, text: String = "hi", createdAt: String? = nil,
        id: String? = nil
    ) -> NewMessage {
        NewMessage(
            id: id, contactId: contactId, direction: direction, sourceLang: direction == .understand ? "th" : "en",
            targetLang: direction == .understand ? "en" : "th", inputKind: .text, inputText: text, createdAt: createdAt)
    }

    static func render(messageId: String, id: String = newStoreId(), createdAt: String, audio: String? = nil, card: String? = nil) -> Render {
        Render(
            id: id, messageId: messageId, targetLang: "th", tone: .warm, toneAuto: true, register: .casual, text: "สวัสดีนะ",
            textForSpeech: "สวัสดีนะ", backTranslation: "Hi there", audioMediaId: audio, videoCardMediaId: card,
            createdAt: createdAt)
    }
}

/// Values received from an async sequence by a background task.
final class Collected<T: Sendable>: Sendable {
    private let store = Mutex<[T]>([])
    var values: [T] { store.withLock { $0 } }
    var count: Int { store.withLock { $0.count } }
    var last: T? { store.withLock { $0.last } }
    func append(_ v: T) { store.withLock { $0.append(v) } }
}

/// Starts iterating `seq` in a task; cancel the task when done.
func collect<S: AsyncSequence & Sendable>(_ seq: S) -> (Collected<S.Element>, Task<Void, Never>) where S.Element: Sendable {
    let c = Collected<S.Element>()
    let task = Task {
        do {
            for try await v in seq { c.append(v) }
        } catch {}
    }
    return (c, task)
}

/// Polls `condition` until it is true or `seconds` pass.
func eventually(within seconds: Double = 5, _ condition: () throws -> Bool) async throws -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return try condition()
}
