import Foundation
#if canImport(os)
import os
#endif

/// The provider clients' log. Only content-free values reach it (labels, attempt numbers, status
/// codes, delays). Uses the unified log on Apple platforms and standard error elsewhere (Linux).
public struct ClientLog: Sendable {
    #if canImport(os)
    private let logger: Logger
    #else
    private let subsystem: String
    #endif

    public init(subsystem: String, category: String) {
        #if canImport(os)
        logger = Logger(subsystem: subsystem, category: category)
        #else
        self.subsystem = "\(subsystem).\(category)"
        #endif
    }

    /// "<label>: attempt <n> failed (<code>); retrying in <s>s"
    public func retrying(label: String, attempt: Int, code: String, delaySeconds: Double) {
        #if canImport(os)
        logger.warning(
            "\(label, privacy: .public): attempt \(attempt) failed (\(code, privacy: .public)); retrying in \(delaySeconds, privacy: .public)s"
        )
        #else
        FileHandle.standardError.write(
            Data("[\(subsystem)] \(label): attempt \(attempt) failed (\(code)); retrying in \(delaySeconds)s\n".utf8))
        #endif
    }

    /// A content-free warning: a fixed event name and a code.
    public func warning(_ event: StaticString, code: String) {
        #if canImport(os)
        logger.warning("\(event, privacy: .public) (\(code, privacy: .public))")
        #else
        FileHandle.standardError.write(Data("[\(subsystem)] \(event) (\(code))\n".utf8))
        #endif
    }
}
