import Foundation

/// Every on-disk location the app and the share extension use, under one root folder:
/// `<container>/Library/Application Support/Nuan`. In production the container is the App Group
/// container; tests pass a temporary directory.
///
/// ```
/// Nuan/
///   app.db (+ -wal, -shm)
///   Media/source   source audio (backed up)
///   Media/audio    render audio (backed up)
///   Media/cards    audio cards (not backed up; rebuilt from the audio)
///   Inbox          shared-in originals waiting for ingest (not backed up)
///   Tmp            scratch files, Gemini request bodies (not backed up)
///   VoiceSamples   voice audition cache (not backed up)
/// ```
///
/// Paths stored in the database are relative (see `relativePath(of:)`), so a container restored on
/// a new phone still resolves.
public struct AppPaths: Sendable, Hashable {
    /// The App Group / test container this was built from.
    public let container: URL
    /// `<container>/Library/Application Support/Nuan`.
    public let root: URL

    public init(container: URL) {
        self.container = container.standardizedFileURL
        self.root = self.container
            .appending(path: "Library", directoryHint: .isDirectory)
            .appending(path: "Application Support", directoryHint: .isDirectory)
            .appending(path: "Nuan", directoryHint: .isDirectory)
    }

    /// The App Group container for `groupIdentifier` (e.g. "group.com.example.nuan").
    /// Throws when the entitlement is missing.
    public static func appGroup(_ groupIdentifier: String) throws -> AppPaths {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            throw StoreError(.invalid, "The App Group container \"\(groupIdentifier)\" is not available.")
        }
        return AppPaths(container: url)
    }

    /// A fresh container in the temporary directory (tests, previews).
    public static func temporary() -> AppPaths {
        AppPaths(container: FileManager.default.temporaryDirectory
            .appending(path: "nuan-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    // MARK: Locations

    public var database: URL { root.appending(path: "app.db", directoryHint: .notDirectory) }
    /// Parent of the three media folders; media rows store paths relative to it.
    public var media: URL { root.appending(path: "Media", directoryHint: .isDirectory) }
    public var mediaSource: URL { media.appending(path: "source", directoryHint: .isDirectory) }
    public var mediaAudio: URL { media.appending(path: "audio", directoryHint: .isDirectory) }
    public var mediaCards: URL { media.appending(path: "cards", directoryHint: .isDirectory) }
    /// Recordings of live conversation turns.
    public var mediaLive: URL { media.appending(path: "live", directoryHint: .isDirectory) }
    public var inbox: URL { root.appending(path: "Inbox", directoryHint: .isDirectory) }
    /// Scratch space; also where the Gemini client stages request bodies.
    public var tmp: URL { root.appending(path: "Tmp", directoryHint: .isDirectory) }
    public var voiceSamples: URL { root.appending(path: "VoiceSamples", directoryHint: .isDirectory) }

    /// Every directory `prepare()` creates, with whether it is excluded from iCloud backup.
    public var directories: [(url: URL, excludedFromBackup: Bool)] {
        [
            (root, false),
            (media, false),
            (mediaSource, false),
            (mediaAudio, false),
            (mediaCards, true),
            (mediaLive, false),
            (inbox, true),
            (tmp, true),
            (voiceSamples, true),
        ]
    }

    /// Creates the folders (idempotent), sets file protection
    /// `completeUntilFirstUserAuthentication` (iOS; files created inside inherit it) and the
    /// backup exclusion flags. Call once per launch in each process before opening the database.
    public func prepare() throws {
        let fm = FileManager.default
        for (dir, excluded) in directories {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: Self.protectionAttributes)
            #if os(iOS)
            try? fm.setAttributes(Self.protectionAttributes, ofItemAtPath: dir.path(percentEncoded: false))
            #endif
            var values = URLResourceValues()
            values.isExcludedFromBackup = excluded
            var u = dir
            try u.setResourceValues(values)
        }
    }

    static var protectionAttributes: [FileAttributeKey: Any] {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        [:]
        #endif
    }

    // MARK: Fresh file names

    /// A new, unused file URL in `Inbox` (`ext` without the dot, e.g. "mov").
    public func newInboxURL(ext: String) -> URL { Self.fresh(in: inbox, ext: ext) }

    /// A new, unused file URL in `Tmp` (`ext` without the dot, e.g. "json").
    public func newTmpURL(ext: String) -> URL { Self.fresh(in: tmp, ext: ext) }

    static func fresh(in dir: URL, ext: String) -> URL {
        let name = ext.isEmpty ? newStoreId() : "\(newStoreId()).\(ext)"
        return dir.appending(path: name, directoryHint: .notDirectory)
    }

    // MARK: Relative paths

    /// `url` relative to `root` (e.g. "Inbox/abc.mov"), or nil when it is outside `root`.
    /// Use this for paths stored in the database (`pendingInputPath`).
    public func relativePath(of url: URL) -> String? {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let full = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard full.hasPrefix(prefix) else { return nil }
        return String(full.dropFirst(prefix.count))
    }

    /// Absolute URL of a path stored relative to `root`.
    public func url(forRelativePath path: String) -> URL {
        root.appending(path: path, directoryHint: .notDirectory)
    }
}

/// A random 20-character id: a UUID without dashes, first 20 hex characters.
public func newStoreId() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20))
}
