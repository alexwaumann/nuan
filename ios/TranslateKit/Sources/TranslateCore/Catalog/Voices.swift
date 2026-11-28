import Foundation

/// A prebuilt Gemini TTS voice (server/src/voices.ts). `sound` is a by-ear hint for picking, not a gender.
public struct Voice: Sendable, Codable, Hashable, Identifiable {
    public enum Sound: String, Sendable, Codable, Hashable {
        case male, female
    }

    public var id: String
    public var label: String
    public var sound: Sound

    public init(id: String, label: String, sound: Sound) {
        self.id = id
        self.label = label
        self.sound = sound
    }
}

public enum Voices {
    public static let defaultVoice = "Achird"

    public static let all: [Voice] = [
        Voice(id: "Achird", label: "Achird — friendly (male-sounding)", sound: .male),
        Voice(id: "Zubenelgenubi", label: "Zubenelgenubi — casual (male-sounding)", sound: .male),
        Voice(id: "Puck", label: "Puck — upbeat (male-sounding)", sound: .male),
        Voice(id: "Umbriel", label: "Umbriel — easy-going (male-sounding)", sound: .male),
        Voice(id: "Algieba", label: "Algieba — smooth (male-sounding)", sound: .male),
        Voice(id: "Sadachbia", label: "Sadachbia — lively (male-sounding)", sound: .male),
        Voice(id: "Iapetus", label: "Iapetus — clear (male-sounding)", sound: .male),
        Voice(id: "Charon", label: "Charon — informative (male-sounding)", sound: .male),
        Voice(id: "Sulafat", label: "Sulafat — warm (female-sounding)", sound: .female),
        Voice(id: "Callirrhoe", label: "Callirrhoe — easy-going (female-sounding)", sound: .female),
        Voice(id: "Vindemiatrix", label: "Vindemiatrix — gentle (female-sounding)", sound: .female),
        Voice(id: "Aoede", label: "Aoede — breezy (female-sounding)", sound: .female),
        Voice(id: "Leda", label: "Leda — youthful (female-sounding)", sound: .female),
        Voice(id: "Kore", label: "Kore — firm (female-sounding)", sound: .female),
    ]

    public static func isKnown(_ id: String) -> Bool { all.contains { $0.id == id } }
}
