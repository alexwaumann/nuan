import Foundation
import Logging

/// The only way server code logs. Events and field names are fixed enums and values are ids,
/// numbers or short codes, so message text, audio, contact details, results and keys cannot reach
/// the log through it.
public struct SafeLog: Sendable {
    public enum Event: String, Sendable {
        case startup = "startup"
        case configProblem = "config_problem"
        case request = "request"
        case requestFailed = "request_failed"
        case rateLimited = "rate_limited"
        case deviceRegistered = "device_registered"
        case sessionCreated = "session_created"
        case jobCreated = "job_created"
        case jobFinished = "job_finished"
        case jobsLost = "jobs_lost"
        case sweep = "sweep"
        case usageWriteFailed = "usage_write_failed"
        case priceMissing = "price_missing"
        case historyCleanup = "elevenlabs_history_cleanup"
        case sampleGenerated = "sample_generated"
        case sampleFailed = "sample_failed"
        case liveTurn = "live_turn"
        case liveSpeech = "live_speech"
    }

    public enum Field: String, Sendable {
        case device, job, kind, status, code, ms, count, cost, method, route, http, provider, model, stage, plan, lang
        case voice, attestation, database, mode, permission, bytes, speaker
    }

    /// A value safe to log.
    public enum Value: Sendable, CustomStringConvertible {
        case id(UUID)
        case int(Int)
        case double(Double)
        /// A short code: at most 64 characters of [A-Za-z0-9_.:/-]; anything else is replaced.
        case code(String)

        public var description: String {
            switch self {
            case .id(let u): return u.uuidString.lowercased()
            case .int(let i): return String(i)
            case .double(let d): return String(format: "%.6f", d)
            case .code(let s): return Self.sanitized(s)
            }
        }

        static func sanitized(_ s: String) -> String {
            let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:/-")
            guard !s.isEmpty, s.count <= 64, s.allSatisfy({ allowed.contains($0) }) else { return "[redacted]" }
            return s
        }
    }

    public let logger: Logger

    public init(_ logger: Logger) {
        self.logger = logger
    }

    public func log(_ level: Logger.Level = .info, _ event: Event, _ fields: [Field: Value] = [:]) {
        var metadata = Logger.Metadata()
        for (k, v) in fields { metadata[k.rawValue] = .string(v.description) }
        logger.log(level: level, Logger.Message(stringLiteral: event.rawValue), metadata: metadata)
    }
}
