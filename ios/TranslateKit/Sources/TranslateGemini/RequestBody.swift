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
    /// A JSON string holding the base64 of these bytes.
    case base64Data(Data)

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
        case .base64Data(let data):
            return 2 + 4 * ((data.count + 2) / 3)
        }
    }

    /// Writes the body to a new file at `url`.
    func write(to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var writer = BufferedWriter { try handle.write(contentsOf: $0) }
        try write(into: &writer)
        try writer.flush()
    }

    /// The body in memory (nothing is written to disk).
    func encoded() throws -> Data {
        var out = Data()
        out.reserveCapacity(try encodedSize())
        var writer = BufferedWriter { out.append($0) }
        try write(into: &writer)
        try writer.flush()
        return out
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
                let chunk = try autoreleasepool(invoking: { try input.read(upToCount: chunkSize) })
                guard let chunk, !chunk.isEmpty else { break }
                try w.append(chunk.base64EncodedData())
                if chunk.count < chunkSize { break }
            }
            try w.append(UInt8(ascii: "\""))
        case .base64Data(let data):
            try w.append(UInt8(ascii: "\""))
            try w.append(data.base64EncodedData())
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

#if !canImport(ObjectiveC)
/// No autorelease pools outside Apple platforms.
@inline(__always) func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }
#endif

/// Collects small writes into ~1 MB blocks before passing them on (to a file or a buffer).
private struct BufferedWriter {
    let sink: (Data) throws -> Void
    var buffer = Data()
    let limit = 1 << 20

    init(sink: @escaping (Data) throws -> Void) {
        self.sink = sink
        buffer.reserveCapacity(limit)
    }

    mutating func append(_ byte: UInt8) throws {
        buffer.append(byte)
        if buffer.count >= limit { try flush() }
    }

    mutating func append(_ data: Data) throws {
        if buffer.count + data.count > limit { try flush() }
        if data.count >= limit {
            try sink(data)
        } else {
            buffer.append(data)
        }
    }

    mutating func flush() throws {
        guard !buffer.isEmpty else { return }
        try sink(buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
