import Foundation
import TranslateCore

/// Whose message an intent describes: someone else's (Understand) or the owner's own (Reply).
public enum IntentPerspective: String, Sendable, Hashable, CaseIterable {
    case theirs, mine

    public init(direction: Direction) {
        self = direction == .reply ? .mine : .theirs
    }
}

/// User-visible wording for intents (web IntentCard.tsx / IntentEditor.tsx), kept here so it can be tested.
public enum IntentWording {
    /// Below this the card warns that the reading is uncertain.
    public static let lowConfidence = 0.6

    /// What a speech act does, in plain words, from the owner's point of view.
    public static func actLabel(_ type: SpeechAct.Kind, _ whose: IntentPerspective) -> String {
        if whose == .mine {
            switch type {
            case .inform: return "Telling them"
            case .request: return "Asking them to"
            default: break
            }
        }
        switch type {
        case .inform: return "Telling you"
        case .ask: return "Asking"
        case .request: return "Asking you to"
        case .invite: return "Inviting"
        case .apologize: return "Apologizing"
        case .thank: return "Thanking"
        case .tease: return "Teasing"
        case .complain: return "Complaining"
        case .reassure: return "Reassuring"
        case .refuse: return "Declining"
        case .greet: return "Greeting"
        case .expressFeeling: return "Sharing a feeling"
        case .other: return "Other"
        }
    }

    /// "a little", "clearly", "strongly"; "" outside 1...3.
    public static func intensityWord(_ intensity: Int) -> String {
        switch intensity {
        case 1: "a little"
        case 2: "clearly"
        case 3: "strongly"
        default: ""
        }
    }

    /// "84% sure" (rounded like `Math.round`).
    public static func confidenceText(_ confidence: Double) -> String {
        "\(Int((confidence * 100).rounded(.toNearestOrAwayFromZero)))% sure"
    }

    public static func isLowConfidence(_ confidence: Double) -> Bool { confidence < lowConfidence }

    /// The warning under a low-confidence gist.
    public static func lowConfidenceWarning(hasAmbiguities: Bool) -> String {
        hasAmbiguities
            ? "This reading is uncertain. Check “Could also mean” below, or re-read with the stronger model."
            : "This reading is uncertain. Re-read with the stronger model to double-check."
    }

    public static func cardTitle(_ whose: IntentPerspective) -> String {
        whose == .theirs ? "What they mean" : "What you mean"
    }

    public static func cardAccessibilityLabel(_ whose: IntentPerspective) -> String {
        whose == .theirs ? "What they meant" : "What you mean"
    }

    public static func actsTitle(_ whose: IntentPerspective) -> String {
        whose == .theirs ? "They are" : "You are"
    }

    public static func transcriptTitle(_ whose: IntentPerspective) -> String {
        whose == .theirs ? "What they said" : "What you said"
    }

    public static func editorTitle(_ whose: IntentPerspective) -> String {
        whose == .mine ? "Edit what you mean" : "Correct the reading"
    }

    /// The transcript is hidden for the owner's own typed text (it is what they just wrote).
    public static func showsTranscript(_ intent: Intent, inputKind: InputKind, whose: IntentPerspective) -> Bool {
        !intent.transcript.isEmpty && !(inputKind == .text && whose == .mine)
    }

    /// Chip text for directness/sincerity (first letter uppercased, as the web CSS does).
    public static func stanceChip(_ raw: String) -> String { raw.capitalizedFirst }

    public static func directnessLabel(_ d: Intent.Directness) -> String {
        switch d {
        case .direct: "Direct"
        case .softened: "Softened"
        case .indirect: "Indirect"
        }
    }

    public static func sincerityLabel(_ s: Intent.Sincerity) -> String {
        switch s {
        case .literal: "Literal"
        case .playful: "Playful"
        case .sarcastic: "Sarcastic"
        case .unclear: "Unclear"
        }
    }

    /// Sarcastic or unclear sincerity gets the warning chip.
    public static func sincerityIsWarning(_ s: Intent.Sincerity) -> Bool { s == .sarcastic || s == .unclear }

    /// "Female speaker"; nil when neutral or for the owner's own message.
    public static func speakerChip(_ gender: SpeakerGender, whose: IntentPerspective) -> String? {
        guard gender != .neutral, whose == .theirs else { return nil }
        return "\(gender.rawValue) speaker".capitalizedFirst
    }

    /// Intensity as dots for the editor's segmented control.
    public static func intensityDots(_ n: Int) -> String { String(repeating: "●", count: max(0, n)) }
}

/// User-visible wording for renders (web RenderCard.tsx).
public enum RenderWording {
    /// "Auto · Warm" when the tone was picked automatically, else "Warm".
    public static func toneSummary(_ render: Render) -> String {
        (render.toneAuto == true ? "Auto · " : "") + Tones.tone(render.tone).label
    }

    /// "How it reads (back from Thai)"; without the language when it is not a known one.
    public static func backTranslationTitle(targetLang: String) -> String {
        if let lang = Languages.get(targetLang) { return "How it reads (back from \(lang.name))" }
        return "How it reads"
    }

    /// The back-translation in curly quotes.
    public static func quoted(_ s: String) -> String { "“\(s)”" }

    public static func audioError(_ error: String) -> String { "Audio couldn't be made: \(error)" }

    /// "Voice: Roger · ElevenLabs" under the player.
    public static func voiceLine(_ voice: String) -> String { "Voice: \(voice)" }

    /// Whether the audio section shows at all.
    public static func showsAudioSection(_ render: Render) -> Bool {
        render.audioMediaId != nil || render.videoCardMediaId != nil || render.audioError != nil
    }

    /// VoiceOver label of the card: "Warm version".
    public static func accessibilityLabel(_ render: Render) -> String { "\(Tones.tone(render.tone).label) version" }
}

/// Small formatting helpers.
public enum UIFormat {
    /// "1:05" from seconds (web `formatDuration`): floors, never negative.
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// VoiceOver form of a duration: "1 minute, 5 seconds".
    public static func spokenDuration(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let f = DateComponentsFormatter()
        f.allowedUnits = s >= 60 ? [.minute, .second] : [.second]
        f.unitsStyle = .full
        return f.string(from: TimeInterval(s)) ?? clock(seconds)
    }

    /// The working hint under the stage list (MessageView.tsx).
    public static func workingHint(inputKind: InputKind) -> String {
        inputKind == .video ? "Long screen recordings take a little longer." : "This usually takes a few seconds."
    }

    /// How a language is listed in pickers: "Thai · ไทย", or just the name when it is the same.
    public static func languageOption(_ l: LanguageInfo) -> String {
        l.name == l.nativeName ? l.name : "\(l.name) · \(l.nativeName)"
    }
}
