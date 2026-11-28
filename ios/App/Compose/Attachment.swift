import AVFoundation
import CoreTransferable
import Foundation
import TranslateUI
import UniformTypeIdentifiers

/// A file waiting to be sent from the compose screen. The file is a copy owned by the compose
/// screen (in the app's Tmp folder); creating the message copies it into Inbox, so a failed
/// attempt keeps the attachment for another try.
struct Attachment: Equatable {
    enum Source: Equatable { case picked, recorded }
    enum Kind: Equatable { case audio, video }

    var url: URL
    var name: String
    var source: Source
    var kind: Kind
    var seconds: Double?
    var size: Int64

    /// "Your recording" or the file name (web Compose).
    var title: String { source == .recorded ? "Your recording" : name }

    /// "0:12 · 120 KB".
    var detail: String {
        let bytes = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        if let seconds { return "\(UIFormat.clock(seconds)) · \(bytes)" }
        return bytes
    }

    static let notMediaMessage = "That doesn't look like an audio or video file."

    /// Audio or video by file type (web `classifyFile`); nil for anything else.
    static func kind(of url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
            if type.conforms(to: .audio) { return .audio }
        }
        if ["ogg", "oga", "opus", "m4a", "mp3", "wav", "aac", "amr", "caf", "flac", "webm", "weba"].contains(ext) {
            return ext == "webm" ? .video : .audio
        }
        if ["mov", "mp4", "m4v", "3gp"].contains(ext) { return .video }
        return nil
    }

    /// Moves or copies `source` into `directory` under a fresh name and describes it.
    /// - Parameter move: take the file over (it is already a private copy) instead of copying.
    static func make(from source: URL, name: String? = nil, source kindOfSource: Source, seconds: Double? = nil, into directory: URL, move: Bool) async throws -> Attachment {
        guard let kind = kind(of: source) else { throw AttachmentError(message: notMediaMessage) }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? (kind == .video ? "mov" : "m4a") : source.pathExtension.lowercased()
        let dest = directory.appending(path: "attachment-\(UUID().uuidString.prefix(12)).\(ext)")
        if move {
            try fm.moveItem(at: source, to: dest)
        } else {
            try fm.copyItem(at: source, to: dest)
        }
        let size = ((try? fm.attributesOfItem(atPath: dest.path(percentEncoded: false))[.size]) as? NSNumber)?.int64Value ?? 0
        var duration = seconds
        if duration == nil {
            if let d = try? await AVURLAsset(url: dest).load(.duration), d.isNumeric, d.seconds > 0 { duration = d.seconds }
        }
        return Attachment(
            url: dest, name: name ?? source.lastPathComponent, source: kindOfSource, kind: kind, seconds: duration, size: size)
    }
}

struct AttachmentError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// A video or audio file handed over by Photos or a drop, received as a file (never loaded into
/// memory) and copied out of the system's temporary location at once.
struct ReceivedMediaFile: Transferable {
    let url: URL
    let originalName: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try ReceivedMediaFile(copying: received.file)
        }
        FileRepresentation(importedContentType: .audio) { received in
            try ReceivedMediaFile(copying: received.file)
        }
    }

    nonisolated init(copying file: URL) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Received", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: "\(UUID().uuidString.prefix(8))-\(file.lastPathComponent)")
        try FileManager.default.copyItem(at: file, to: dest)
        url = dest
        originalName = file.lastPathComponent
    }
}
