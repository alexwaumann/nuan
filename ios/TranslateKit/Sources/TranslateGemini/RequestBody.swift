import Foundation
import TranslateCore

/// A JSON request body described as a tree, written straight to a file so large inputs (audio as
/// base64, the response schema) are never assembled in memory as one string.
indirect enum JSONBody: Sendable {
    /// Keys are written in this order (mirrors the object literals in gemini.ts).
    case object([(String, JSONBody)])
    case array([JSONBody])
    case string(String)
    case bool(Bool)
    /// Already-serialized JSON, written verbatim (the response schema).
    case raw(Data)
    /// A JSON string holding the base64 of a file's bytes, encoded in chunks.
    case base64File(URL)

    /// Exact number of bytes `write(to:)` produces for the file parts, used to refuse oversized
    /// bodies before writing anything. Strings and raw parts are counted exactly too.
    func encodedSize() throws -> Int {
        switch self {
        case .object(let members):
            var total = 2 + max(0, members.count - 1)  // braces and commas
            for (key, value) in members {
                total += try JSONBody.escaped(key).count + 1 + value.encodedSize()
            }
            return total
        case .array(let items):
            var total = 2 + max(0, items.count - 1)
            for item in items { total += try item.encodedSize() }
            return total
        case .string(let s): return try JSONBody.escaped(s).count
        case .bool(let b): return b ? 4 : 5
        case .raw(let data): return data.count
        case .base64File(let url):
            let size = try JSONBody.fileSize(url)
            return 2 + 4 * ((size + 2) / 3)
        }
    }

    /// Writes the body to a new file at `url`.
    func write(to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var writer = BufferedWriter(handle: handle)
        try write(into: &writer)
        try writer.flush()
    }

    private func write(into w: inout BufferedWriter) throws {
        switch self {
        case .object(let members):
            try w.append(UInt8(ascii: "{"))
            for (i, (key, value)) in members.enumerated() {
                if i > 0 { try w.append(UInt8(ascii: ",")) }
                try w.append(JSONBody.escaped(key))
                try w.append(UInt8(ascii: ":"))
                try value.write(into: &w)
            }
            try w.append(UInt8(ascii: "}"))
        case .array(let items):
            try w.append(UInt8(ascii: "["))
            for (i, item) in items.enumerated() {
                if i > 0 { try w.append(UInt8(ascii: ",")) }
                try item.write(into: &w)
            }
            try w.append(UInt8(ascii: "]"))
        case .string(let s):
            try w.append(JSONBody.escaped(s))
        case .bool(let b):
            try w.append(Data((b ? "true" : "false").utf8))
        case .raw(let data):
            try w.append(data)
        case .base64File(let url):
            try w.append(UInt8(ascii: "\""))
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            // A multiple of 3 so each chunk encodes without padding except the last.
            let chunkSize = 3 * 256 * 1024
            while true {
                let chunk = try autoreleasepool { try input.read(upToCount: chunkSize) }
                guard let chunk, !chunk.isEmpty else { break }
                try w.append(chunk.base64EncodedData())
                if chunk.count < chunkSize { break }
            }
            try w.append(UInt8(ascii: "\""))
        }
    }

    /// A JSON string literal (quotes included), UTF-8.
    static func escaped(_ s: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(s)
    }

    static func fileSize(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.intValue ?? 0
    }
}

/// Collects small writes into ~1 MB blocks before hitting the file.
private struct BufferedWriter {
    let handle: FileHandle
    var buffer = Data()
    let limit = 1 << 20

    init(handle: FileHandle) {
        self.handle = handle
        buffer.reserveCapacity(limit)
    }

    mutating func append(_ byte: UInt8) throws {
        buffer.append(byte)
        if buffer.count >= limit { try flush() }
    }

    mutating func append(_ data: Data) throws {
        if buffer.count + data.count > limit { try flush() }
        if data.count >= limit {
            try handle.write(contentsOf: data)
        } else {
            buffer.append(data)
        }
    }

    mutating func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
