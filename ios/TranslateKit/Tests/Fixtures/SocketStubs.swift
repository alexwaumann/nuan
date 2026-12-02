import Foundation
import Synchronization

/// Real TCP endpoints on 127.0.0.1 for the two ways a server can be unreachable: nothing listens
/// (the connection is refused at once), or the connection is accepted and nothing ever comes back
/// (a firewall that drops traffic, a server that hangs). URLSession sees them as it would on a phone.
public enum SocketStubs {
    /// A port nothing listens on: connecting is refused.
    public static func refusingURL() throws -> URL {
        let fd = try boundSocket()
        let port = try localPort(fd)
        close(fd)
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    static func boundSocket() throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        return fd
    }

    static func localPort(_ fd: Int32) throws -> UInt16 {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard ok == 0 else { throw POSIXError(.EIO) }
        return UInt16(bigEndian: addr.sin_port)
    }
}

/// Accepts connections and never answers (keeps them open until `stop()` or deinit).
public final class SilentServer: Sendable {
    private final class Shared: Sendable {
        let accepted = Mutex<[Int32]>([])
        let stopped = Atomic<Bool>(false)
    }

    private let fd: Int32
    public let url: URL
    private let shared = Shared()

    public init() throws {
        fd = try SocketStubs.boundSocket()
        guard listen(fd, 64) == 0 else {
            close(fd)
            throw POSIXError(.EIO)
        }
        url = URL(string: "http://127.0.0.1:\(try SocketStubs.localPort(fd))")!
        let fd = self.fd
        let shared = self.shared
        let thread = Thread {
            while !shared.stopped.load(ordering: .relaxed) {
                let client = accept(fd, nil, nil)
                if client < 0 { break }
                shared.accepted.withLock { $0.append(client) }
            }
        }
        thread.start()
    }

    /// Connections accepted so far.
    public var connections: Int { shared.accepted.withLock { $0.count } }

    public func stop() {
        guard !shared.stopped.exchange(true, ordering: .relaxed) else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        for c in shared.accepted.withLock({ $0 }) { close(c) }
    }

    deinit { stop() }
}
