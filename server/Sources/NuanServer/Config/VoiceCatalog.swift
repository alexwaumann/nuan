import Foundation
import TranslateCore
import TranslateElevenLabs

/// "gemini" or "elevenlabs".
public enum VoiceProviderID: String, Codable, Sendable, CaseIterable, Hashable {
    case gemini
    case elevenlabs

    /// Shown after the voice name: "Kore · Gemini".
    var displayName: String {
        switch self {
        case .gemini: "Gemini"
        case .elevenlabs: "ElevenLabs"
        }
    }
}

/// One voice anyone may use (from `config/voices.json`).
public struct CatalogVoice: Codable, Sendable, Equatable {
    public var provider: VoiceProviderID
    public var id: String
    /// Display name, e.g. "Kore".
    public var label: String
    /// Short description, e.g. "firm".
    public var description: String?
    /// A by-ear hint for picking ("male", "female"), not a gender.
    public var sound: String

    public init(provider: VoiceProviderID, id: String, label: String, description: String? = nil, sound: String) {
        self.provider = provider
        self.id = id
        self.label = label
        self.description = description
        self.sound = sound
    }
}

/// The curated voice list. Data, not code: the owner edits `config/voices.json`.
public struct VoiceCatalog: Codable, Sendable, Equatable {
    public var defaultVoice: VoiceRef
    public var voices: [CatalogVoice]

    public struct VoiceRef: Codable, Sendable, Equatable, Hashable {
        public var provider: VoiceProviderID
        public var id: String

        public init(provider: VoiceProviderID, id: String) {
            self.provider = provider
            self.id = id
        }
    }

    public init(defaultVoice: VoiceRef, voices: [CatalogVoice]) {
        self.defaultVoice = defaultVoice
        self.voices = voices
    }

    /// A starting subset of `Voices.all`, used when there is no config file.
    public static let builtIn = VoiceCatalog(
        defaultVoice: VoiceRef(provider: .gemini, id: Voices.defaultVoice),
        voices: ["Achird", "Puck", "Charon", "Sulafat", "Aoede", "Kore"].compactMap { id in
            Voices.all.first { $0.id == id }.map { v in
                let parts = v.label.components(separatedBy: " — ")
                let description = parts.count > 1 ? parts[1].components(separatedBy: " (").first : nil
                return CatalogVoice(provider: .gemini, id: v.id, label: v.id, description: description, sound: v.sound.rawValue)
            }
        })

    public static func load(_ url: URL) throws -> VoiceCatalog {
        guard FileManager.default.fileExists(atPath: url.path) else { return .builtIn }
        return try JSONDecoder().decode(VoiceCatalog.self, from: Data(contentsOf: url))
    }

    public func voice(_ provider: VoiceProviderID, _ id: String) -> CatalogVoice? {
        voices.first { $0.provider == provider && $0.id == id }
    }

    /// Problems that stop the server from starting.
    public func problems() -> [String] {
        var out: [String] = []
        var seen = Set<VoiceRef>()
        for v in voices {
            if !seen.insert(VoiceRef(provider: v.provider, id: v.id)).inserted {
                out.append("voice \(v.provider.rawValue)/\(v.id) is listed twice")
            }
            if let problem = Self.idProblem(v.provider, v.id) { out.append(problem) }
        }
        if voice(defaultVoice.provider, defaultVoice.id) == nil { out.append("the default voice is not in the list") }
        return out
    }

    /// Why a voice id is not valid for its provider, or nil.
    static func idProblem(_ provider: VoiceProviderID, _ id: String) -> String? {
        switch provider {
        case .gemini:
            Voices.isKnown(id) ? nil : "\(id) is not a known Gemini voice"
        case .elevenlabs:
            ElevenLabsVoiceID.isValid(id) ? nil : "\(id) is not a valid ElevenLabs voice id"
        }
    }
}
