import Foundation

// Shared enumerations. Raw values are the wire spellings (snake_case where it applies), so stored
// JSON and the golden fixtures decode unchanged. `allCases` order is significant: the golden
// catalog follows it.

/// Formality of a message.
public enum Register: String, Sendable, Codable, CaseIterable, Hashable {
    case intimate, casual, polite, formal
}

/// A tone preset id. See `Tones` for labels and styles.
public enum ToneID: String, Sendable, Codable, CaseIterable, Hashable {
    case warm, chill, excited, playful, affectionate, sincere, reassuring, direct
}

/// A tone, or "auto": use the tone that best matches the mood of the message itself (`Intent.suggestedTone`).
/// Codes as the plain string (`"auto"` or the tone id).
public enum ToneChoice: Sendable, Hashable, Codable, CustomStringConvertible {
    case auto
    case tone(ToneID)

    public init?(rawValue: String) {
        if rawValue == "auto" {
            self = .auto
        } else if let t = ToneID(rawValue: rawValue) {
            self = .tone(t)
        } else {
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .auto: "auto"
        case .tone(let t): t.rawValue
        }
    }

    public var description: String { rawValue }

    /// `"auto"` followed by every tone, in order.
    public static var allCases: [ToneChoice] { [.auto] + ToneID.allCases.map(ToneChoice.tone) }

    /// The concrete tone: itself, or for `.auto` the intent's suggestion, else `Tones.defaultTone`.
    public func resolved(suggested: ToneID?) -> ToneID {
        switch self {
        case .auto: suggested ?? Tones.defaultTone
        case .tone(let t): t
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        guard let v = ToneChoice(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown tone \"\(raw)\"")
        }
        self = v
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// "understand": someone else's message, explained to the owner. "reply": the owner's message, rendered for someone else.
public enum Direction: String, Sendable, Codable, CaseIterable, Hashable {
    case understand, reply
}

public enum SpeakerGender: String, Sendable, Codable, CaseIterable, Hashable {
    case male, female, neutral
}

public enum InputKind: String, Sendable, Codable, CaseIterable, Hashable {
    case text, audio, video
}

public enum MessageStatus: String, Sendable, Codable, CaseIterable, Hashable {
    case queued
    case extractingAudio = "extracting_audio"
    case understanding
    case ready
    case failed

    /// Short label for the status.
    public var label: String {
        switch self {
        case .queued: "Waiting"
        case .extractingAudio: "Extracting audio"
        case .understanding: "Understanding"
        case .ready: "Ready"
        case .failed: "Failed"
        }
    }
}

/// A contact's age relative to the owner.
public enum RelativeAge: String, Sendable, Codable, CaseIterable, Hashable {
    case older, peer, younger, unknown
}
