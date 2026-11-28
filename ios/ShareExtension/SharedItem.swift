import Foundation
import TranslateStore
import UniformTypeIdentifiers

/// What was shared into the extension.
enum SharedItem: Sendable, Equatable {
    /// Audio or video, already copied into `Inbox`.
    case media(SharedFile)
    /// Plain text (or the text of a shared link).
    case text(String)
}

struct SharedFile: Sendable, Equatable {
    /// The copy in `Inbox`; the pipeline takes it over.
    var url: URL
    /// The name the sending app gave it, for display.
    var displayName: String
    /// From the shared type; refined by the probe.
    var looksLikeVideo: Bool
    var byteCount: Int64
}

/// Reads the single shared attachment. Files are copied into `Inbox` with
/// `loadFileRepresentation` (streamed by the file system; never loaded into memory). Runs off the
/// main actor: item-provider callbacks arrive on arbitrary queues.
nonisolated enum SharedItemLoader {
    enum LoadError: Error {
        /// No attachment of a type this extension accepts.
        case nothingUsable
        /// The sending app did not hand the item over.
        case unreadable
    }

    /// Longest text read from a shared text file.
    static let maxTextFileBytes = 256 * 1024

    /// The first attachment that is a movie, audio, plain text or a URL (in that order of preference).
    static func pick(_ providers: [NSItemProvider]) -> (NSItemProvider, UTType)? {
        let preferences: [UTType] = [.movie, .audio, .plainText, .url]
        for wanted in preferences {
            for provider in providers {
                if let type = provider.registeredTypeIdentifiers.lazy.compactMap(UTType.init)
                    .first(where: { $0.conforms(to: wanted) })
                {
                    return (provider, type)
                }
            }
        }
        return nil
    }

    static func load(_ provider: NSItemProvider, type: UTType, paths: AppPaths) async throws -> SharedItem {
        if type.conforms(to: .movie) || type.conforms(to: .audio) {
            return .media(try await copyFile(provider, type: type, paths: paths))
        }
        if type.conforms(to: .plainText) {
            return .text(try await loadText(provider, type: type))
        }
        if type.conforms(to: .url) {
            return .text(try await loadURLText(provider, type: type))
        }
        throw LoadError.nothingUsable
    }

    // MARK: Files

    private static func copyFile(_ provider: NSItemProvider, type: UTType, paths: AppPaths) async throws -> SharedFile {
        do {
            return try await withCheckedThrowingContinuation { (c: CheckedContinuation<SharedFile, any Error>) in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    // The file is only valid inside this callback: copy it now.
                    guard let url else {
                        c.resume(throwing: error ?? LoadError.unreadable)
                        return
                    }
                    c.resume(with: Result { try adopt(url, type: type, paths: paths) })
                }
            }
        } catch {
            // Some apps only register a file URL or raw data for the type.
            return try await loadItemFallback(provider, type: type, paths: paths)
        }
    }

    private static func loadItemFallback(_ provider: NSItemProvider, type: UTType, paths: AppPaths) async throws -> SharedFile {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<SharedFile, any Error>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                do {
                    switch item {
                    case let url as URL where url.isFileURL:
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        c.resume(returning: try adopt(url, type: type, paths: paths))
                    case let data as Data:
                        let dest = paths.newInboxURL(ext: fileExtension(nil, type: type))
                        try FileManager.default.createDirectory(at: paths.inbox, withIntermediateDirectories: true)
                        try data.write(to: dest, options: .atomic)
                        c.resume(returning: SharedFile(
                            url: dest, displayName: defaultName(type), looksLikeVideo: type.conforms(to: .movie),
                            byteCount: Int64(data.count)))
                    default:
                        c.resume(throwing: error ?? LoadError.unreadable)
                    }
                } catch {
                    c.resume(throwing: error)
                }
            }
        }
    }

    /// Copies `source` into a fresh Inbox file with a sensible extension.
    private static func adopt(_ source: URL, type: UTType, paths: AppPaths) throws -> SharedFile {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.inbox, withIntermediateDirectories: true)
        let dest = paths.newInboxURL(ext: fileExtension(source, type: type))
        try fm.copyItem(at: source, to: dest)
        let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let name = source.lastPathComponent
        return SharedFile(
            url: dest, displayName: name.isEmpty ? defaultName(type) : name, looksLikeVideo: type.conforms(to: .movie),
            byteCount: size)
    }

    /// The source's own extension, else the type's, else a generic one; lowercased.
    static func fileExtension(_ source: URL?, type: UTType) -> String {
        if let ext = source?.pathExtension, !ext.isEmpty, ext.count <= 8 { return ext.lowercased() }
        if let ext = type.preferredFilenameExtension { return ext.lowercased() }
        return type.conforms(to: .movie) ? "mov" : "m4a"
    }

    private static func defaultName(_ type: UTType) -> String {
        type.conforms(to: .movie) ? "Video" : "Audio"
    }

    // MARK: Text

    private static func loadText(_ provider: NSItemProvider, type: UTType) async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, any Error>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                if let text = text(from: item) {
                    c.resume(returning: text)
                } else {
                    c.resume(throwing: error ?? LoadError.unreadable)
                }
            }
        }
    }

    /// A shared link: the text of the URL itself (some chat apps hand text over this way); a file
    /// URL to a small text file gives its contents.
    private static func loadURLText(_ provider: NSItemProvider, type: UTType) async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, any Error>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                if let text = text(from: item) {
                    c.resume(returning: text)
                } else {
                    c.resume(throwing: error ?? LoadError.unreadable)
                }
            }
        }
    }

    private static func text(from item: (any NSSecureCoding)?) -> String? {
        let text: String?
        switch item {
        case let s as String: text = s
        case let s as NSAttributedString: text = s.string
        case let d as Data: text = String(data: d, encoding: .utf8)
        case let url as URL where url.isFileURL: text = readTextFile(url)
        case let url as URL: text = url.absoluteString
        default: text = nil
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func readTextFile(_ url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxTextFileBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
