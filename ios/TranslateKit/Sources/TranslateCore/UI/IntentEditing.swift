import Foundation

/// The editable slice of an intent, as held in the edit form (web/src/lib/intentPatch.ts).
public struct IntentDraft: Sendable, Hashable {
    public var gist: String
    public var speechActs: [SpeechAct]
    public var emotion: Intent.Emotion
    public var stance: Intent.Stance
    public var implied: [String]
    public var mustPreserve: [String]

    public init(gist: String, speechActs: [SpeechAct], emotion: Intent.Emotion, stance: Intent.Stance, implied: [String], mustPreserve: [String]) {
        self.gist = gist
        self.speechActs = speechActs
        self.emotion = emotion
        self.stance = stance
        self.implied = implied
        self.mustPreserve = mustPreserve
    }

    public init(_ intent: Intent) {
        self.init(
            gist: intent.gist, speechActs: intent.speechActs, emotion: intent.emotion, stance: intent.stance,
            implied: intent.implied, mustPreserve: intent.mustPreserve)
    }
}

/// A draft the user cannot save; `message` is shown as is.
public struct IntentEditError: Error, LocalizedError, Sendable, Equatable {
    public var message: String

    public init(message: String) { self.message = message }

    public var errorDescription: String? { message }
}

extension IntentPatch {
    /// A patch holding only the fields that changed, text trimmed (JavaScript `trim`) and blank list
    /// items and speech acts dropped. Nil when nothing changed. Throws `IntentEditError` when the
    /// draft is invalid (empty gist or emotion, or a value outside the schema such as intensity 4).
    public static func build(original: Intent, draft: IntentDraft) throws(IntentEditError) -> IntentPatch? {
        func cleanList(_ xs: [String]) -> [String] { xs.map(JSString.trim).filter { !$0.isEmpty } }
        var emotion = draft.emotion
        emotion.primary = JSString.trim(emotion.primary)
        emotion.evidence = JSString.trim(emotion.evidence)
        let cleaned = IntentDraft(
            gist: JSString.trim(draft.gist),
            speechActs: draft.speechActs
                .map { SpeechAct(type: $0.type, content: JSString.trim($0.content), needsReply: $0.needsReply) }
                .filter { !$0.content.isEmpty },
            emotion: emotion,
            stance: draft.stance,
            implied: cleanList(draft.implied),
            mustPreserve: cleanList(draft.mustPreserve))
        if cleaned.gist.isEmpty { throw IntentEditError(message: "The gist can't be empty.") }
        if cleaned.emotion.primary.isEmpty { throw IntentEditError(message: "Name the main emotion (for example “neutral”).") }

        let before = IntentDraft(original)
        var patch = IntentPatch()
        if cleaned.gist != before.gist { patch.gist = cleaned.gist }
        if cleaned.speechActs != before.speechActs { patch.speechActs = cleaned.speechActs }
        if cleaned.emotion != before.emotion { patch.emotion = cleaned.emotion }
        if cleaned.stance != before.stance { patch.stance = cleaned.stance }
        if cleaned.implied != before.implied { patch.implied = cleaned.implied }
        if cleaned.mustPreserve != before.mustPreserve { patch.mustPreserve = cleaned.mustPreserve }
        if patch.isEmpty { return nil }

        let issues = (try? JSONValue(encoding: patch)).map(IntentPatch.issues(in:)) ?? []
        if let first = issues.first { throw IntentEditError(message: first.message) }
        return patch
    }
}
