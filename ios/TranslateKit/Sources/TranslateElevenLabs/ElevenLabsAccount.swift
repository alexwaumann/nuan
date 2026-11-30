import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The plan and this month's credits (`GET /v1/user/subscription`).
public struct ElevenLabsSubscription: Sendable, Hashable, Codable {
    /// "free", "starter", "creator", ...
    public var tier: String
    /// Credits used this period.
    public var used: Int
    /// Credits included this period.
    public var limit: Int
    /// "active", "past_due", ...
    public var status: String?

    public init(tier: String, used: Int, limit: Int, status: String? = nil) {
        self.tier = tier
        self.used = used
        self.limit = limit
        self.status = status
    }

    public var isOutOfCredits: Bool { limit > 0 && used >= limit }

    /// "Starter plan".
    public var planName: String {
        let t = tier.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "ElevenLabs plan" : "\(t.capitalized(with: Locale(identifier: "en_US"))) plan"
    }

    /// "94 of 40,000 credits used this month".
    public var usage: String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        let u = f.string(from: NSNumber(value: used)) ?? String(used)
        let l = f.string(from: NSNumber(value: limit)) ?? String(limit)
        return "\(u) of \(l) credits used this month"
    }
}

/// Outcome of checking an ElevenLabs key (Settings: Check and save, Test).
public enum ElevenLabsKeyCheck: Sendable, Equatable {
    /// The key works. The plan is nil when the key may not read it (no "user: read" permission).
    case valid(ElevenLabsSubscription?)
    /// The key works but this month's credits are used up; it is saved anyway.
    case outOfCredits(ElevenLabsSubscription)
    /// Too many requests right now; the key is saved anyway.
    case rateLimited
    case invalidKey
    /// The key lacks a permission the app needs ("text_to_speech", "voices_read").
    case missingPermission(String)
    /// ElevenLabs could not be reached; the UI offers "Save without checking".
    case offline
    /// Any other answer; `status` is the HTTP code.
    case failed(status: Int)

    public var canSave: Bool {
        switch self {
        case .valid, .outOfCredits, .rateLimited: true
        default: false
        }
    }

    public var subscription: ElevenLabsSubscription? {
        switch self {
        case .valid(let s): s
        case .outOfCredits(let s): s
        default: nil
        }
    }

    /// Text to show; nil when the key works and its plan was read.
    public var message: String? {
        switch self {
        case .valid(let s):
            s == nil ? "The key works. To see your credits here, allow \u{201C}user: read\u{201D} for this key on elevenlabs.io." : nil
        case .outOfCredits: "The key works, but you're out of ElevenLabs credits for this month."
        case .rateLimited: "The key works, but ElevenLabs is busy right now."
        case .invalidKey: "ElevenLabs didn't accept that key. Check that you copied all of it."
        case .missingPermission(let p):
            "This key doesn't have the \u{201C}\(ElevenLabsPermission.displayName(p))\u{201D} permission. Edit the key on elevenlabs.io and allow it."
        case .offline: "Couldn't reach ElevenLabs. Check your connection."
        case .failed(let status): "Couldn't check the key right now (ElevenLabs returned error \(status)). Try again later."
        }
    }
}

/// The account's plan and credits, and the key check.
public struct ElevenLabsAccount: Sendable {
    public static let timeout: Duration = .seconds(20)
    /// A voice id that does not exist. Text to speech for it answers 404 (nothing generated, no
    /// credits) when the key may use text to speech, and "missing permission" when it may not.
    static let probeVoiceID = "NuanPermissionCheck0"

    let client: ElevenLabsClient

    public init(client: ElevenLabsClient) {
        self.client = client
    }

    /// The plan and credits for the stored key (or `key`). Throws `ProviderError`.
    public func subscription(key: String? = nil) async throws -> ElevenLabsSubscription {
        let (data, _) = try await client.request(
            "GET", path: "v1/user/subscription", timeout: Self.timeout, label: "account", key: key)
        guard let s = Self.decodeSubscription(data) else {
            throw ProviderError("ElevenLabs returned an unreadable account summary.", retryable: true)
        }
        return s
    }

    static func decodeSubscription(_ data: Data) -> ElevenLabsSubscription? {
        struct Raw: Decodable {
            var tier: String?
            var character_count: Int?
            var character_limit: Int?
            var status: String?
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data), let used = raw.character_count,
            let limit = raw.character_limit
        else { return nil }
        return ElevenLabsSubscription(tier: raw.tier ?? "", used: used, limit: limit, status: raw.status)
    }

    /// Checks `key` without storing it: the plan (`user_read`, optional), the voice list
    /// (`voices_read`) and text to speech (`text_to_speech`, probed without generating anything).
    /// No retries. Nothing here spends credits.
    public func check(key: String) async -> ElevenLabsKeyCheck {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .invalidKey }

        // 1. Plan and credits.
        var subscription: ElevenLabsSubscription?
        switch await exchange("GET", path: "v1/user/subscription", key: key) {
        case .transport: return .offline
        case .answer(let status, let data):
            switch status {
            case 200..<300:
                subscription = Self.decodeSubscription(data)
            default:
                if let outcome = Self.blocking(status: status, data: data, allowMissing: ElevenLabsPermission.userRead) {
                    return outcome
                }
            }
        }

        // 2. Voices.
        switch await exchange("GET", path: "v2/voices", query: [URLQueryItem(name: "page_size", value: "1")], key: key) {
        case .transport: return .offline
        case .answer(let status, let data):
            if !(200..<300).contains(status), let outcome = Self.blocking(status: status, data: data, required: ElevenLabsPermission.voicesRead) {
                return outcome
            }
        }

        // 3. Text to speech, for a voice that does not exist (404 when allowed).
        let probe = Data(#"{"model_id":"eleven_v4","text":"."}"#.utf8)
        switch await exchange("POST", path: "v1/text-to-speech/\(Self.probeVoiceID)", json: probe, key: key) {
        case .transport: return .offline
        case .answer(let status, let data):
            if !(200..<300).contains(status), status != 404,
                let outcome = Self.blocking(status: status, data: data, required: ElevenLabsPermission.textToSpeech)
            {
                // Only a definite key or permission problem blocks; anything else is left to the first real use.
                switch outcome {
                case .invalidKey, .missingPermission: return outcome
                default: break
                }
            }
        }

        if let subscription, subscription.isOutOfCredits { return .outOfCredits(subscription) }
        return .valid(subscription)
    }

    private enum Exchange {
        case transport
        case answer(Int, Data)
    }

    private func exchange(_ method: String, path: String, query: [URLQueryItem] = [], json: Data? = nil, key: String) async -> Exchange {
        do {
            let (data, response) = try await client.raw(
                method, path: path, query: query, json: json, timeout: Self.timeout, label: "key check", key: key)
            return .answer(response.statusCode, data)
        } catch {
            return .transport
        }
    }

    /// The outcome for a failed step, or nil to carry on.
    /// - Parameters:
    ///   - allowMissing: a missing permission that is fine (the plan is optional).
    ///   - required: the permission this step needs, named when the body does not say.
    static func blocking(status: Int, data: Data, allowMissing: String? = nil, required: String? = nil) -> ElevenLabsKeyCheck? {
        let body = ElevenLabsErrorBody.decode(data)
        if body?.isInvalidKey == true { return .invalidKey }
        if body?.isMissingPermission == true {
            let p = body?.missingPermission ?? required ?? allowMissing ?? ""
            if let allowMissing, p == allowMissing { return nil }
            return .missingPermission(p)
        }
        if body?.isOutOfCredits == true { return nil }
        switch status {
        case 401: return .invalidKey
        case 403:
            if allowMissing != nil { return nil }
            return .missingPermission(required ?? "")
        case 429: return .rateLimited
        default: return .failed(status: status)
        }
    }
}

/// What the app needs from ElevenLabs besides speech. Implemented by `LiveElevenLabsService` and
/// by a fake in TranslatePipeline.
public protocol ElevenLabsServicing: Sendable {
    /// Checks a key without storing it.
    func checkKey(_ key: String) async -> ElevenLabsKeyCheck
    /// The plan and credits for the stored key.
    func subscription() async throws -> ElevenLabsSubscription
    /// The stored key's voices, own voices first.
    func voices() async throws -> [ElevenLabsVoice]
}

public struct LiveElevenLabsService: ElevenLabsServicing {
    let account: ElevenLabsAccount
    let voiceList: ElevenLabsVoices

    public init(client: ElevenLabsClient) {
        account = ElevenLabsAccount(client: client)
        voiceList = ElevenLabsVoices(client: client)
    }

    public func checkKey(_ key: String) async -> ElevenLabsKeyCheck { await account.check(key: key) }
    public func subscription() async throws -> ElevenLabsSubscription { try await account.subscription() }
    public func voices() async throws -> [ElevenLabsVoice] { try await voiceList.list() }
}
