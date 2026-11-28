import Foundation
import GRDB
import TranslateCore

// TranslateStore: the GRDB database shared by the app and the share extension, its repositories,
// observation, cross-process leases, MediaStore, KeychainStore and AppPaths. See ios/PLAN.md
// ("Persistence", "Jobs, suspension, recovery").

public enum TranslateStoreModule {
    public static let name = "TranslateStore"
    public static let dependsOn = [TranslateCoreModule.name, "GRDB"]

    /// SQLite version GRDB links against.
    public static func sqliteVersion() throws -> String {
        let db = try DatabaseQueue()
        return try db.read { try String.fetchOne($0, sql: "SELECT sqlite_version()") ?? "" }
    }
}

/// A store failure with user-facing wording (server `HttpError` messages where they exist).
public struct StoreError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// The input is invalid (server 400).
        case invalid
        /// The row does not exist (server 404).
        case notFound
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var errorDescription: String? { message }
}
