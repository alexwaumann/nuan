import Foundation
import GRDB
import Synchronization
import TranslateCore
import notify

/// What caused a change ping.
public enum DatabaseChange: Sendable, Hashable {
    /// A write transaction in this process committed changes.
    case local
    /// Another process (or another connection to the same file) committed changes.
    case external
}

/// The database shared by the app and the share extension: a GRDB `DatabasePool` (WAL) on
/// `AppPaths.database`, or an in-memory queue for tests and previews.
///
/// - Busy timeout 5 s; GRDB opens every write transaction IMMEDIATE, so writers from the two
///   processes never overlap.
/// - `observesSuspensionNotifications`: post `AppDatabase.suspend()` when the app goes to the
///   background or the extension resigns active, `AppDatabase.resume()` when it comes back.
/// - After every commit that changed rows, a Darwin notification (`darwinName`) is posted. Each
///   process listens to it; when the file changed under it (`PRAGMA data_version`), it tells its
///   own GRDB observers (`ValueObservation`s refetch) and emits `.external` on `changes()`.
public final class AppDatabase: Sendable {
    /// Direct GRDB access. Prefer the repositories.
    public let writer: any DatabaseWriter
    /// Source of "now" for timestamps written by the repositories (injectable for tests).
    public let clock: @Sendable () -> Date
    /// The Darwin notification name, nil for an in-memory database.
    public let darwinName: String?

    private let hub = ChangeHub()
    private let commitObserver: CommitObserver
    private let dataVersion = Mutex<Int>(0)
    private let darwin = Mutex<DarwinChannel?>(nil)

    /// Lease duration (PLAN.md: leases are 30 s, renewed every 10 s).
    public static let leaseDuration: TimeInterval = 30
    public static let leaseRenewInterval: TimeInterval = 10

    /// Darwin notification name for an App Group (both processes must use the same one).
    public static func darwinName(forGroup groupIdentifier: String) -> String { "\(groupIdentifier).db-changed" }

    /// Connection settings used for every pool.
    public static func configuration() -> Configuration {
        var c = Configuration()
        c.busyMode = .timeout(5)
        c.observesSuspensionNotifications = true
        c.label = "Between"
        return c
    }

    /// Opens (creating and migrating when needed) the pool at `paths.database`.
    /// Call `paths.prepare()` first.
    public static func open(
        paths: AppPaths,
        darwinName: String?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> AppDatabase {
        try open(at: paths.database, darwinName: darwinName, clock: clock)
    }

    /// Opens (creating and migrating when needed) a pool at `url`.
    public static func open(
        at url: URL,
        darwinName: String?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path(percentEncoded: false), configuration: configuration())
        return try AppDatabase(writer: pool, darwinName: darwinName, clock: clock)
    }

    /// An empty in-memory database (tests, previews). No Darwin pings.
    public static func inMemory(clock: @escaping @Sendable () -> Date = { Date() }) throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue(configuration: configuration()), darwinName: nil, clock: clock)
    }

    /// Wraps any GRDB writer: runs the migrations and starts change tracking.
    public init(writer: any DatabaseWriter, darwinName: String?, clock: @escaping @Sendable () -> Date = { Date() }) throws {
        self.writer = writer
        self.clock = clock
        self.darwinName = darwinName
        try Schema.migrator.migrate(writer)

        let hub = self.hub
        let channel = darwinName.map(DarwinChannel.init(name:))
        commitObserver = CommitObserver { [weak channel] in
            channel?.post()
            hub.send(.local)
        }
        try writer.writeWithoutTransaction { db in
            db.add(transactionObserver: commitObserver, extent: .databaseLifetime)
            let v = try Int.fetchOne(db, sql: "PRAGMA data_version") ?? 0
            dataVersion.withLock { $0 = v }
        }
        if let channel {
            channel.start { [weak self] in self?.checkForExternalChanges() }
            darwin.withLock { $0 = channel }
        }
    }

    deinit {
        darwin.withLock { $0?.cancel() }
    }

    /// The schema is current.
    public func hasCompletedMigrations() throws -> Bool {
        try writer.read { try Schema.migrator.hasCompletedMigrations($0) }
    }

    // MARK: Change pings

    /// One element per committed local write that changed rows, and per detected change made by the
    /// other process. Pings coalesce while the consumer is busy (only the newest is buffered).
    public func changes() -> AsyncStream<DatabaseChange> { hub.stream() }

    /// Checks whether another connection changed the file and, if so, refreshes this process's
    /// observers and emits `.external`. Called on every Darwin ping; also call it when the app
    /// returns to the foreground (a ping may have been missed while suspended). Never throws.
    @discardableResult
    public func checkForExternalChanges() -> Bool {
        do {
            let changed = try writer.writeWithoutTransaction { db -> Bool in
                let v = try Int.fetchOne(db, sql: "PRAGMA data_version") ?? 0
                guard dataVersion.withLock({ $0 != v }) else { return false }
                try db.inTransaction {
                    try db.notifyChanges(in: .fullDatabase)
                    return .commit
                }
                // Only after the observers were told, so a failure (e.g. suspended) retries next time.
                dataVersion.withLock { $0 = v }
                return true
            }
            if changed { hub.send(.external) }
            return changed
        } catch {
            return false
        }
    }

    // MARK: Suspension (0xdead10cc)

    /// Suspends every GRDB database in this process: no new locks are taken and running
    /// statements are interrupted. Post on app background and on extension resign-active.
    public static func suspend() {
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
    }

    /// Lifts `suspend()`. Post when the process becomes active again, or from a background task
    /// that needs the database.
    public static func resume() {
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }

    // MARK: Repositories

    public var settings: SettingsRepository { SettingsRepository(db: self) }
    public var contacts: ContactRepository { ContactRepository(db: self) }
    public var messages: MessageRepository { MessageRepository(db: self) }
    public var mediaRows: MediaRepository { MediaRepository(db: self) }
    public var modelOverrides: ModelOverridesRepository { ModelOverridesRepository(db: self) }
    public var voicePreferences: VoicePreferencesRepository { VoicePreferencesRepository(db: self) }

    /// `clock()` as a stored timestamp.
    func nowString() -> String { Timestamp.string(from: clock()) }
}

// MARK: - Internals

/// Fans pings out to every `changes()` stream.
final class ChangeHub: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<DatabaseChange>.Continuation]>([:])

    func stream() -> AsyncStream<DatabaseChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: DatabaseChange.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    func send(_ change: DatabaseChange) {
        for c in continuations.withLock({ Array($0.values) }) { c.yield(change) }
    }
}

/// Notices commits that changed rows (not the `notifyChanges` refreshes done for the other
/// process, so pings never bounce back and forth). GRDB calls it on the writer's queue only.
final class CommitObserver: TransactionObserver, @unchecked Sendable {
    private var changed = false
    private let onCommit: @Sendable () -> Void

    init(onCommit: @escaping @Sendable () -> Void) {
        self.onCommit = onCommit
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) { changed = true }
    func databaseDidCommit(_ db: Database) {
        guard changed else { return }
        changed = false
        onCommit()
    }
    func databaseDidRollback(_ db: Database) { changed = false }
}

/// A Darwin (cross-process) notification: posted after local commits, observed on a private queue.
final class DarwinChannel: Sendable {
    let name: String
    private let token = Mutex<Int32?>(nil)
    private let queue = DispatchQueue(label: "Between.AppDatabase.darwin")

    init(name: String) {
        self.name = name
    }

    func start(_ handler: @escaping @Sendable () -> Void) {
        var t: Int32 = 0
        let status = notify_register_dispatch(name, &t, queue) { _ in handler() }
        if status == NOTIFY_STATUS_OK { token.withLock { $0 = t } }
    }

    func post() {
        notify_post(name)
    }

    func cancel() {
        token.withLock { t in
            if let v = t { notify_cancel(v) }
            t = nil
        }
    }

    deinit { cancel() }
}
