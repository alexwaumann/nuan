import Fluent
import Foundation

// Database rows. None of them holds message content: devices hold public keys, jobs hold only
// ciphertext and content-free metadata, usage rows hold counts and costs.

/// "standard": a spending allowance is checked before each job. "unlimited": no checks.
public enum Plan: String, Codable, Sendable, CaseIterable {
    case standard
    case unlimited
}

public final class DeviceRecord: Model, @unchecked Sendable {
    public static let schema = "devices"

    @ID(key: .id) public var id: UUID?
    /// P-256 ECDSA public key (X9.63 uncompressed, 65 bytes): verifies the device's signatures.
    @Field(key: "signing_key") public var signingKey: Data
    /// P-256 key agreement public key (X9.63 uncompressed, 65 bytes): results are encrypted to it.
    @Field(key: "encryption_key") public var encryptionKey: Data
    @Field(key: "plan") public var plan: String
    /// "development" or "appAttest": how the registration was verified.
    @Field(key: "attestation") public var attestation: String
    /// App Attest key id, once attestation is implemented.
    @OptionalField(key: "attest_key_id") public var attestKeyId: String?
    @Field(key: "created_at") public var createdAt: Date
    @OptionalField(key: "last_seen_at") public var lastSeenAt: Date?

    public init() {}

    public init(id: UUID? = nil, signingKey: Data, encryptionKey: Data, plan: Plan, attestation: String, createdAt: Date) {
        self.id = id
        self.signingKey = signingKey
        self.encryptionKey = encryptionKey
        self.plan = plan.rawValue
        self.attestation = attestation
        self.createdAt = createdAt
    }

    public var planValue: Plan { Plan(rawValue: plan) ?? .standard }
}

/// An extra voice one device may use (for example the owner's own ElevenLabs voice).
public final class VoiceGrantRecord: Model, @unchecked Sendable {
    public static let schema = "voice_grants"

    @ID(key: .id) public var id: UUID?
    @Field(key: "device_id") public var deviceID: UUID
    @Field(key: "provider") public var provider: String
    @Field(key: "voice_id") public var voiceID: String
    @Field(key: "label") public var label: String
    @Field(key: "created_at") public var createdAt: Date

    public init() {}

    public init(deviceID: UUID, provider: VoiceProviderID, voiceID: String, label: String, createdAt: Date) {
        self.deviceID = deviceID
        self.provider = provider.rawValue
        self.voiceID = voiceID
        self.label = label
        self.createdAt = createdAt
    }
}

/// A one-time random value the device signs (registration and sessions).
public final class ChallengeRecord: Model, @unchecked Sendable {
    public static let schema = "challenges"

    @ID(key: .id) public var id: UUID?
    @Field(key: "nonce") public var nonce: Data
    @Field(key: "expires_at") public var expiresAt: Date

    public init() {}

    public init(nonce: Data, expiresAt: Date) {
        self.nonce = nonce
        self.expiresAt = expiresAt
    }
}

/// A bearer token, stored as its SHA-256.
public final class DeviceSessionRecord: Model, @unchecked Sendable {
    public static let schema = "sessions"

    @ID(key: .id) public var id: UUID?
    @Field(key: "token_hash") public var tokenHash: String
    @Field(key: "device_id") public var deviceID: UUID
    @Field(key: "expires_at") public var expiresAt: Date

    public init() {}

    public init(tokenHash: String, deviceID: UUID, expiresAt: Date) {
        self.tokenHash = tokenHash
        self.deviceID = deviceID
        self.expiresAt = expiresAt
    }
}

public enum JobKind: String, Codable, Sendable, CaseIterable {
    case understand
    case render
}

public enum JobStatus: String, Codable, Sendable, CaseIterable {
    /// Running on this server.
    case running
    /// Finished; the result (encrypted) waits for the device.
    case succeeded
    /// Finished with an error; the error details (encrypted) wait for the device.
    case failed
    /// The server stopped while it ran. Submit again with a new id.
    case lost
    /// The result was not acknowledged in time and was deleted.
    case expired
    /// The device acknowledged the result; it was deleted.
    case acknowledged

    var isFinished: Bool { self == .succeeded || self == .failed }
}

public final class JobRecord: Model, @unchecked Sendable {
    public static let schema = "jobs"

    @ID(key: .id) public var id: UUID?
    @Field(key: "device_id") public var deviceID: UUID
    /// The id the device chose (unique per device): resubmitting it never creates a second job.
    @Field(key: "client_id") public var clientID: String
    @Field(key: "kind") public var kind: String
    @Field(key: "status") public var status: String
    /// Content-free code when the job failed or was lost.
    @OptionalField(key: "error_code") public var errorCode: String?
    @Field(key: "created_at") public var createdAt: Date
    @OptionalField(key: "finished_at") public var finishedAt: Date?
    /// When an unacknowledged result is deleted.
    @OptionalField(key: "expires_at") public var expiresAt: Date?
    /// HPKE encapsulated key and ciphertext of the result. Nil once acknowledged or expired.
    @OptionalField(key: "result_encapsulated_key") public var resultEncapsulatedKey: Data?
    @OptionalField(key: "result_ciphertext") public var resultCiphertext: Data?
    /// The allowance estimate held while the job runs.
    @Field(key: "estimate_usd") public var estimateUSD: Double
    /// Summary of the provider calls (see `usage_calls` for each call).
    @Field(key: "cost_usd") public var costUSD: Double
    @Field(key: "provider_calls") public var providerCalls: Int
    @Field(key: "milliseconds") public var milliseconds: Int

    public init() {}

    public init(deviceID: UUID, clientID: String, kind: JobKind, createdAt: Date, estimateUSD: Double) {
        self.deviceID = deviceID
        self.clientID = clientID
        self.kind = kind.rawValue
        self.status = JobStatus.running.rawValue
        self.createdAt = createdAt
        self.estimateUSD = estimateUSD
        self.costUSD = 0
        self.providerCalls = 0
        self.milliseconds = 0
    }

    public var statusValue: JobStatus { JobStatus(rawValue: status) ?? .lost }
    public var kindValue: JobKind { JobKind(rawValue: kind) ?? .understand }
}

/// One provider call. Content-free.
public final class UsageCallRecord: Model, @unchecked Sendable {
    public static let schema = "usage_calls"

    @ID(key: .id) public var id: UUID?
    /// Nil for calls the owner made with the admin commands (voice samples).
    @OptionalField(key: "device_id") public var deviceID: UUID?
    @OptionalField(key: "job_id") public var jobID: UUID?
    /// "understand", "render" or "sample".
    @Field(key: "job_kind") public var jobKind: String
    /// The call's label: "understand", "render", "back-translation", "drift-check", "speech".
    @Field(key: "stage") public var stage: String
    @Field(key: "provider") public var provider: String
    @Field(key: "model") public var model: String
    @OptionalField(key: "thinking_level") public var thinkingLevel: String?
    @Field(key: "input_text_tokens") public var inputTextTokens: Int
    @Field(key: "input_audio_tokens") public var inputAudioTokens: Int
    @Field(key: "output_text_tokens") public var outputTextTokens: Int
    @Field(key: "output_audio_tokens") public var outputAudioTokens: Int
    @Field(key: "thought_tokens") public var thoughtTokens: Int
    @Field(key: "total_tokens") public var totalTokens: Int
    @OptionalField(key: "audio_seconds") public var audioSeconds: Double?
    @OptionalField(key: "characters") public var characters: Int?
    @Field(key: "milliseconds") public var milliseconds: Int
    @Field(key: "attempts") public var attempts: Int
    @Field(key: "outcome") public var outcome: String
    @OptionalField(key: "error_code") public var errorCode: String?
    /// USD from the price table in effect when the call started; 0 when the model has no price
    /// (then `priced` is false).
    @Field(key: "cost_usd") public var costUSD: Double
    @Field(key: "priced") public var priced: Bool
    @Field(key: "created_at") public var createdAt: Date

    public init() {}
}

struct CreateDevices: AsyncMigration {
    func prepare(on db: any Database) async throws {
        try await db.schema(DeviceRecord.schema)
            .id()
            .field("signing_key", .data, .required)
            .field("encryption_key", .data, .required)
            .field("plan", .string, .required)
            .field("attestation", .string, .required)
            .field("attest_key_id", .string)
            .field("created_at", .datetime, .required)
            .field("last_seen_at", .datetime)
            .unique(on: "signing_key")
            .create()
    }

    func revert(on db: any Database) async throws { try await db.schema(DeviceRecord.schema).delete() }
}

struct CreateVoiceGrants: AsyncMigration {
    func prepare(on db: any Database) async throws {
        try await db.schema(VoiceGrantRecord.schema)
            .id()
            .field("device_id", .uuid, .required, .references(DeviceRecord.schema, "id", onDelete: .cascade))
            .field("provider", .string, .required)
            .field("voice_id", .string, .required)
            .field("label", .string, .required)
            .field("created_at", .datetime, .required)
            .unique(on: "device_id", "provider", "voice_id")
            .create()
    }

    func revert(on db: any Database) async throws { try await db.schema(VoiceGrantRecord.schema).delete() }
}

struct CreateChallenges: AsyncMigration {
    func prepare(on db: any Database) async throws {
        try await db.schema(ChallengeRecord.schema)
            .id()
            .field("nonce", .data, .required)
            .field("expires_at", .datetime, .required)
            .create()
    }

    func revert(on db: any Database) async throws { try await db.schema(ChallengeRecord.schema).delete() }
}

struct CreateSessions: AsyncMigration {
    func prepare(on db: any Database) async throws {
        try await db.schema(DeviceSessionRecord.schema)
            .id()
            .field("token_hash", .string, .required)
            .field("device_id", .uuid, .required, .references(DeviceRecord.schema, "id", onDelete: .cascade))
            .field("expires_at", .datetime, .required)
            .unique(on: "token_hash")
            .create()
    }

    func revert(on db: any Database) async throws { try await db.schema(DeviceSessionRecord.schema).delete() }
}

struct CreateJobs: AsyncMigration {
    func prepare(on db: any Database) async throws {
        try await db.schema(JobRecord.schema)
            .id()
            .field("device_id", .uuid, .required, .references(DeviceRecord.schema, "id", onDelete: .cascade))
            .field("client_id", .string, .required)
            .field("kind", .string, .required)
            .field("status", .string, .required)
            .field("error_code", .string)
            .field("created_at", .datetime, .required)
            .field("finished_at", .datetime)
            .field("expires_at", .datetime)
            .field("result_encapsulated_key", .data)
            .field("result_ciphertext", .data)
            .field("estimate_usd", .double, .required)
            .field("cost_usd", .double, .required)
            .field("provider_calls", .int, .required)
            .field("milliseconds", .int, .required)
            .unique(on: "device_id", "client_id")
            .create()
    }

    func revert(on db: any Database) async throws { try await db.schema(JobRecord.schema).delete() }
}

struct CreateUsageCalls: AsyncMigration {
    func prepare(on db: any Database) async throws {
        try await db.schema(UsageCallRecord.schema)
            .id()
            .field("device_id", .uuid)
            .field("job_id", .uuid)
            .field("job_kind", .string, .required)
            .field("stage", .string, .required)
            .field("provider", .string, .required)
            .field("model", .string, .required)
            .field("thinking_level", .string)
            .field("input_text_tokens", .int, .required)
            .field("input_audio_tokens", .int, .required)
            .field("output_text_tokens", .int, .required)
            .field("output_audio_tokens", .int, .required)
            .field("thought_tokens", .int, .required)
            .field("total_tokens", .int, .required)
            .field("audio_seconds", .double)
            .field("characters", .int)
            .field("milliseconds", .int, .required)
            .field("attempts", .int, .required)
            .field("outcome", .string, .required)
            .field("error_code", .string)
            .field("cost_usd", .double, .required)
            .field("priced", .bool, .required)
            .field("created_at", .datetime, .required)
            .create()
    }

    func revert(on db: any Database) async throws { try await db.schema(UsageCallRecord.schema).delete() }
}

public enum Migrations {
    public static let all: [any Migration] = [
        CreateDevices(), CreateVoiceGrants(), CreateChallenges(), CreateSessions(), CreateJobs(), CreateUsageCalls(),
    ]
}
