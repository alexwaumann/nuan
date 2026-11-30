import Foundation
import Vapor

/// An error answer: `{"error": {"code": "...", "message": "..."}}` with a stable `code`.
public struct APIError: AbortError, Sendable {
    public var status: HTTPResponseStatus
    public var code: String
    public var message: String
    public var headers: HTTPHeaders = [:]

    public init(_ status: HTTPResponseStatus, _ code: String, _ message: String) {
        self.status = status
        self.code = code
        self.message = message
    }

    public var reason: String { message }

    static func invalid(_ message: String) -> APIError { APIError(.badRequest, "invalid_request", message) }
    static let unauthorized = APIError(.unauthorized, "unauthorized", "Missing or expired session token.")
    static let notFound = APIError(.notFound, "not_found", "Not found.")
    static func rateLimited(retryAfter seconds: Int) -> APIError {
        var e = APIError(.tooManyRequests, "rate_limited", "Too many requests. Try again later.")
        e.headers.replaceOrAdd(name: .retryAfter, value: String(seconds))
        return e
    }
}

struct ErrorBody: Content {
    struct Detail: Content {
        var code: String
        var message: String
    }

    var error: Detail
}

/// Turns every error into the JSON error shape and logs only the route, status and code.
struct APIErrorMiddleware: AsyncMiddleware {
    let log: SafeLog

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch {
            let api = Self.apiError(error)
            let level: Logger.Level = api.status.code >= 500 ? .error : .notice
            log.log(level, .requestFailed, [
                .method: .code(request.method.rawValue), .route: .code(Self.route(request)),
                .http: .int(Int(api.status.code)), .code: .code(api.code),
            ])
            let response = Response(status: api.status, headers: api.headers)
            try response.content.encode(ErrorBody(error: .init(code: api.code, message: api.message)))
            return response
        }
    }

    static func apiError(_ error: any Error) -> APIError {
        switch error {
        case let e as APIError:
            return e
        case let e as DecodingError:
            return .invalid("The request body is not valid: \(describe(e)).")
        case let e as any AbortError:
            switch e.status {
            case .payloadTooLarge: return APIError(.payloadTooLarge, "request_too_large", "The request is too large.")
            case .notFound: return .notFound
            case .unsupportedMediaType:
                return APIError(.unsupportedMediaType, "unsupported_media_type", "Send application/json.")
            default:
                // Vapor's own aborts carry framework wording, never request content.
                return APIError(e.status, e.status.code < 500 ? "invalid_request" : "internal_error", e.reason)
            }
        default:
            return APIError(.internalServerError, "internal_error", "Something went wrong on the server.")
        }
    }

    /// Where in the body decoding failed, without echoing values.
    static func describe(_ e: DecodingError) -> String {
        func path(_ c: DecodingError.Context) -> String {
            let p = c.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
            return p.isEmpty ? "body" : p
        }
        switch e {
        case .keyNotFound(let key, let c):
            let base = path(c)
            return "missing \(base == "body" ? key.stringValue : base + "." + key.stringValue)"
        case .typeMismatch(_, let c): return "wrong type at \(path(c))"
        case .valueNotFound(_, let c): return "missing value at \(path(c))"
        case .dataCorrupted(let c): return "invalid value at \(path(c))"
        @unknown default: return "invalid"
        }
    }

    /// The matched route pattern ("/v1/jobs/:id"), never the raw path.
    static func route(_ request: Request) -> String {
        guard let route = request.route else { return "unmatched" }
        return "/" + route.path.map { $0.description }.joined(separator: "/")
    }
}

/// One line per request: method, route pattern, status, time. No query, headers or body.
struct AccessLogMiddleware: AsyncMiddleware {
    let log: SafeLog

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let start = ContinuousClock.now
        let response = try await next.respond(to: request)
        var fields: [SafeLog.Field: SafeLog.Value] = [
            .method: .code(request.method.rawValue), .route: .code(APIErrorMiddleware.route(request)),
            .http: .int(Int(response.status.code)), .ms: .int(milliseconds(since: start)),
        ]
        if let device = request.storage[AuthenticatedDeviceKey.self]?.id { fields[.device] = .id(device) }
        log.log(.info, .request, fields)
        return response
    }
}

func milliseconds(since start: ContinuousClock.Instant) -> Int {
    let (s, atto) = (ContinuousClock.now - start).components
    return Int(s) * 1000 + Int(atto / 1_000_000_000_000_000)
}
