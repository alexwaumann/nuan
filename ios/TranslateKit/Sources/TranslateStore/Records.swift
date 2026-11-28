import Foundation
import GRDB
import TranslateCore

// Row types. `MessageRow` and `MediaRow` are the full stored rows (including the internal job
// columns); reads for the UI return Core's `Message`.

extension Direction: DatabaseValueConvertible {}
extension InputKind: DatabaseValueConvertible {}
extension MessageStatus: DatabaseValueConvertible {}

/// Kind of a stored media file; decides its folder under `Media/`.
public enum MediaKind: String, Sendable, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    /// Normalized source audio of an audio/video message (`Media/source`, backed up).
    case sourceAudio = "source_audio"
    /// Spoken version of a render (`Media/audio`, backed up).
    case renderAudio = "render_audio"
    /// MP4 audio card of a render (`Media/cards`, not backed up; rebuilt from the audio).
    case renderCard = "render_card"

    /// Folder name under `Media/`.
    public var folder: String {
        switch self {
        case .sourceAudio: "source"
        case .renderAudio: "audio"
        case .renderCard: "cards"
        }
    }
}

/// A full `messages` row.
public struct MessageRow: Sendable, Hashable, Codable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "messages"

    public var id: String
    public var contactId: String?
    public var direction: Direction
    public var sourceLang: String
    public var targetLang: String
    public var inputKind: InputKind
    public var inputText: String?
    public var audioMediaId: String?
    /// Shared-in or recorded original waiting for ingest, relative to `AppPaths.root`
    /// (see `AppPaths.relativePath(of:)`). Cleared once the audio is extracted.
    public var pendingInputPath: String?
    public var status: MessageStatus
    public var error: String?
    /// `Intent` as JSON; use `intent`.
    public var intentJSON: String?
    public var intentEdited: Bool
    /// `RenderRequest` as JSON; use `pendingRender`.
    public var pendingRenderJSON: String?
    /// "app" or "ext:<uuid>" while a process works on the message.
    public var leaseOwner: String?
    /// Seconds since 1970 when the lease ends.
    public var leaseUntil: Double?
    /// How many times recovery re-enqueued the message.
    public var resumeCount: Int
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        contactId: String?,
        direction: Direction,
        sourceLang: String,
        targetLang: String,
        inputKind: InputKind,
        inputText: String?,
        audioMediaId: String? = nil,
        pendingInputPath: String? = nil,
        status: MessageStatus = .queued,
        error: String? = nil,
        intentJSON: String? = nil,
        intentEdited: Bool = false,
        pendingRenderJSON: String? = nil,
        leaseOwner: String? = nil,
        leaseUntil: Double? = nil,
        resumeCount: Int = 0,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.contactId = contactId
        self.direction = direction
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.inputKind = inputKind
        self.inputText = inputText
        self.audioMediaId = audioMediaId
        self.pendingInputPath = pendingInputPath
        self.status = status
        self.error = error
        self.intentJSON = intentJSON
        self.intentEdited = intentEdited
        self.pendingRenderJSON = pendingRenderJSON
        self.leaseOwner = leaseOwner
        self.leaseUntil = leaseUntil
        self.resumeCount = resumeCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The stored intent; nil when absent or when the stored JSON no longer validates
    /// (server `Intent.safeParse`).
    public var intent: Intent? {
        get { intentJSON.flatMap { try? Intent.validated(from: Data($0.utf8)) } }
        set { intentJSON = newValue.flatMap(StoreJSON.encode) }
    }

    /// Render to run once the intent is ready (automatic reply render or a manual render).
    public var pendingRender: RenderRequest? {
        get { pendingRenderJSON.flatMap { StoreJSON.decode(RenderRequest.self, $0) } }
        set { pendingRenderJSON = newValue.flatMap(StoreJSON.encode) }
    }

    /// Whether some process holds an unexpired lease at `now`.
    public func isLeased(at now: Date) -> Bool {
        guard leaseOwner != nil, let until = leaseUntil else { return false }
        return until > now.timeIntervalSince1970
    }

    /// Core's `Message` with the given renders.
    public func message(renders: [Render]) -> Message {
        Message(
            id: id, contactId: contactId, direction: direction, sourceLang: sourceLang, targetLang: targetLang,
            inputKind: inputKind, inputText: inputText, audioMediaId: audioMediaId, status: status, error: error,
            intent: intent, intentEdited: intentEdited, renders: renders, createdAt: createdAt)
    }
}

/// A full `media` row.
public struct MediaRow: Sendable, Hashable, Codable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "media"

    public var id: String
    /// Path relative to `AppPaths.media`, e.g. "audio/abc.m4a".
    public var file: String
    public var mime: String
    public var kind: MediaKind
    public var size: Int64
    public var messageId: String?
    public var createdAt: String
    /// Set when the file was removed (retention); the row stays.
    public var purgedAt: String?

    public init(
        id: String, file: String, mime: String, kind: MediaKind, size: Int64, messageId: String?, createdAt: String,
        purgedAt: String? = nil
    ) {
        self.id = id
        self.file = file
        self.mime = mime
        self.kind = kind
        self.size = size
        self.messageId = messageId
        self.createdAt = createdAt
        self.purgedAt = purgedAt
    }
}

/// Gemini model ids chosen in Settings > Advanced > Models; nil means the built-in default
/// (`GeminiModels.defaults`). Kept apart from Core's `Settings`.
public struct ModelOverrides: Sendable, Hashable, Codable {
    public var reasoning: String?
    public var reasoningSmart: String?
    public var tts: String?

    public init(reasoning: String? = nil, reasoningSmart: String? = nil, tts: String? = nil) {
        self.reasoning = reasoning
        self.reasoningSmart = reasoningSmart
        self.tts = tts
    }

    public static let none = ModelOverrides()

    /// Blank strings become nil; others are trimmed.
    public var normalized: ModelOverrides {
        func n(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        return ModelOverrides(reasoning: n(reasoning), reasoningSmart: n(reasoningSmart), tts: n(tts))
    }
}

/// Which service voices replies and voice samples. Gemini always reads and writes the messages.
public enum VoiceProvider: String, Sendable, Hashable, Codable, CaseIterable {
    case gemini
    case elevenLabs

    /// "Gemini" / "ElevenLabs".
    public var displayName: String {
        switch self {
        case .gemini: "Gemini"
        case .elevenLabs: "ElevenLabs"
        }
    }
}

/// Voice choices kept apart from Core's `Settings` (like `ModelOverrides`): the provider, the
/// ElevenLabs voice (id plus the name shown in Settings) and an ElevenLabs model override.
/// The Gemini voice stays in `Settings.voice`.
public struct VoicePreferences: Sendable, Hashable, Codable {
    public var provider: VoiceProvider
    public var elevenLabsVoiceId: String?
    public var elevenLabsVoiceName: String?
    /// nil means the default (`eleven_v4`).
    public var elevenLabsModel: String?

    public init(
        provider: VoiceProvider = .gemini, elevenLabsVoiceId: String? = nil, elevenLabsVoiceName: String? = nil,
        elevenLabsModel: String? = nil
    ) {
        self.provider = provider
        self.elevenLabsVoiceId = elevenLabsVoiceId
        self.elevenLabsVoiceName = elevenLabsVoiceName
        self.elevenLabsModel = elevenLabsModel
    }

    /// Gemini, nothing else set.
    public static let defaults = VoicePreferences()

    /// Blank strings become nil; others are trimmed.
    public var normalized: VoicePreferences {
        func n(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        return VoicePreferences(
            provider: provider, elevenLabsVoiceId: n(elevenLabsVoiceId), elevenLabsVoiceName: n(elevenLabsVoiceName),
            elevenLabsModel: n(elevenLabsModel))
    }

    /// ElevenLabs voice ids are short alphanumeric strings ("CwhRBWXzGAHq8TQ4Fs17").
    public static func isValidElevenLabsVoiceId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }

    /// Model ids are short ASCII identifiers ("eleven_v4").
    public static func isValidModelId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64
            && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_-.".unicodeScalars.contains($0)) }
    }
}

/// Position in the history list: messages are ordered by `(createdAt, id)` descending.
public struct MessageCursor: Sendable, Hashable, Codable {
    public var createdAt: String
    public var id: String

    public init(createdAt: String, id: String) {
        self.createdAt = createdAt
        self.id = id
    }

    /// The cursor just after `message` (pass as `before` to get the next page).
    public init(_ message: Message) {
        self.init(createdAt: message.createdAt, id: message.id)
    }
}

/// A message to insert (server `insertMessage` minus the connector).
public struct NewMessage: Sendable, Hashable {
    public var id: String?
    public var contactId: String?
    public var direction: Direction
    public var sourceLang: String
    public var targetLang: String
    public var inputKind: InputKind
    public var inputText: String?
    /// Relative to `AppPaths.root` (see `AppPaths.relativePath(of:)`).
    public var pendingInputPath: String?
    /// For replies: the render to run once the intent is ready.
    public var pendingRender: RenderRequest?
    /// Defaults to the database clock.
    public var createdAt: String?

    public init(
        id: String? = nil,
        contactId: String?,
        direction: Direction,
        sourceLang: String,
        targetLang: String,
        inputKind: InputKind,
        inputText: String?,
        pendingInputPath: String? = nil,
        pendingRender: RenderRequest? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.contactId = contactId
        self.direction = direction
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.inputKind = inputKind
        self.inputText = inputText
        self.pendingInputPath = pendingInputPath
        self.pendingRender = pendingRender
        self.createdAt = createdAt
    }
}

/// A message as the UI observes it: Core's `Message` plus the job state it cannot carry.
public struct MessageSnapshot: Sendable, Hashable, Identifiable {
    public var message: Message
    /// A render request is waiting (pass to `Progress.stages(for:renderPending:)`).
    public var renderPending: Bool
    /// The original is still waiting to be ingested.
    public var inputPending: Bool

    public var id: String { message.id }

    public init(message: Message, renderPending: Bool, inputPending: Bool) {
        self.message = message
        self.renderPending = renderPending
        self.inputPending = inputPending
    }
}

/// JSON for stored blobs.
enum StoreJSON {
    static func encode<T: Encodable>(_ value: T) -> String? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
