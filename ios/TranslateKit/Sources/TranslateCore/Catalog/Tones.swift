import Foundation

/// A tone preset with its prompt and speech styles (server/src/tones.ts).
public struct Tone: Sendable, Codable, Hashable, Identifiable {
    public var id: ToneID
    public var label: String
    public var description: String
    public var emoji: String
    /// How the wording should feel (fed to the render prompt).
    public var textStyle: String
    /// Delivery instruction for TTS. Never mentions gender, age or accent.
    public var ttsStyle: String

    public init(id: ToneID, label: String, description: String, emoji: String, textStyle: String, ttsStyle: String) {
        self.id = id
        self.label = label
        self.description = description
        self.emoji = emoji
        self.textStyle = textStyle
        self.ttsStyle = ttsStyle
    }

    public var preset: TonePreset { TonePreset(id: id, label: label, description: description, emoji: emoji) }
}

public enum Tones {
    /// The fallback when "auto" finds nothing stronger.
    public static let defaultTone: ToneID = .warm

    /// Every tone, in display order; `warm` first.
    public static let all: [Tone] = [
        Tone(
            id: .warm, label: "Warm", description: "Friendly and caring.", emoji: "☺️",
            textStyle: "Friendly, caring and relaxed. Soft particles, nothing over the top.",
            ttsStyle: "warm and gentle, smiling, casual, relaxed pace"),
        Tone(
            id: .chill, label: "Chill", description: "Laid-back, low-key, no big deal.", emoji: "😎",
            textStyle: "Laid-back and low-key. Short, easygoing phrasing; understatement over enthusiasm.",
            ttsStyle: "relaxed and easygoing, unhurried, slightly lazy casual delivery"),
        Tone(
            id: .excited, label: "Excited", description: "Upbeat and enthusiastic.", emoji: "🤩",
            textStyle: "Upbeat and enthusiastic. Energetic word choice and intensifiers; an exclamation or elongated word is fine.",
            ttsStyle: "excited and upbeat, bright energetic voice, a little faster"),
        Tone(
            id: .playful, label: "Playful", description: "Teasing, fun, a wink in it.", emoji: "😜",
            textStyle: "Playful and teasing, light-hearted; a little cheeky wordplay or a laugh is welcome, never mean.",
            ttsStyle: "playful and teasing, grinning, light bouncy delivery with a hint of laughter"),
        Tone(
            id: .affectionate, label: "Affectionate", description: "Sweet and tender, for someone special.", emoji: "🥰",
            textStyle: "Sweet, tender and affectionate. Cute softening particles and endearing phrasing fit here.",
            ttsStyle: "soft, tender and affectionate, intimate and sweet, slow and warm"),
        Tone(
            id: .sincere, label: "Sincere", description: "Earnest and heartfelt, no joking.", emoji: "🙏",
            textStyle: "Earnest and heartfelt. Plain, genuine wording; no jokes, no chat-speak.",
            ttsStyle: "sincere and heartfelt, calm, earnest and steady"),
        Tone(
            id: .reassuring, label: "Reassuring", description: "Calming, it's-all-okay.", emoji: "🤗",
            textStyle: "Calming and reassuring. Gentle, supportive phrasing that takes pressure off.",
            ttsStyle: "calm, soothing and reassuring, gentle slow pace"),
        Tone(
            id: .direct, label: "Direct", description: "Clear and to the point, still friendly.", emoji: "👉",
            textStyle: "Clear and to the point, friendly but without extra softeners or filler.",
            ttsStyle: "clear and matter-of-fact, friendly, even pace"),
    ]

    /// The tone for an id (server `getTone`).
    public static func tone(_ id: ToneID) -> Tone {
        all.first { $0.id == id } ?? all[0]
    }

    /// Display data only (server `tonePresets`).
    public static var presets: [TonePreset] { all.map(\.preset) }

    /// Register descriptions shared by prompts (language-neutral).
    public static func registerDescription(_ register: Register) -> String {
        switch register {
        case .intimate: "intimate (partner / very close friend)"
        case .casual: "casual (someone close; everyday spoken language)"
        case .polite: "polite (friendly but respectful)"
        case .formal: "formal (respectful, service or business)"
        }
    }

    /// Delivery instruction for speech synthesis (`SpeechRequest.style`).
    public static func ttsStyle(for tone: ToneID, register: Register) -> String {
        let reg =
            register == .formal || register == .polite
            ? "polite, natural conversational" : "natural conversational, like talking to someone close"
        return "\(Tones.tone(tone).ttsStyle); \(reg)"
    }
}
