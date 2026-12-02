import Foundation
import TranslateCore

extension Stages {
    /// One turn of a live conversation, as the server receives it.
    public struct LiveTurnInput: Sendable {
        public var speaker: LiveSpeaker
        public var ownerGender: SpeakerGender
        public var owner: any LanguageProfile
        public var other: LivePerson
        public var otherLanguage: any LanguageProfile
        public var register: Register
        public var context: [LiveContextTurn]
        public var audio: AudioInput

        public init(
            speaker: LiveSpeaker, ownerGender: SpeakerGender, owner: any LanguageProfile, other: LivePerson,
            otherLanguage: any LanguageProfile, register: Register, context: [LiveContextTurn], audio: AudioInput
        ) {
            self.speaker = speaker
            self.ownerGender = ownerGender
            self.owner = owner
            self.other = other
            self.otherLanguage = otherLanguage
            self.register = register
            self.context = context
            self.audio = audio
        }

        /// The language spoken in the audio.
        public var source: any LanguageProfile { speaker == .owner ? owner : otherLanguage }
        /// The language the listener reads.
        public var target: any LanguageProfile { speaker == .owner ? otherLanguage : owner }
    }

    /// The one call of a live turn: transcript and interpretation, validated (one corrective retry,
    /// as every structured call). Uses `effort` as the thinking level. An empty transcript or
    /// translation means nothing intelligible was heard; callers report that rather than fail.
    public func liveTurn(_ input: LiveTurnInput, effort: ReasoningEffort?) async throws -> LiveTurnOutput {
        let prompt = Prompts.liveTurn(
            speaker: input.speaker, ownerGender: input.ownerGender, owner: input.owner, other: input.other,
            otherLanguage: input.otherLanguage, register: input.register, context: input.context)
        var output = try await generateValidated(
            LiveTurnOutput.self,
            StructuredRequest(
                system: prompt.system, prompt: prompt.prompt, audio: input.audio, schemaJSON: LiveTurnOutput.schemaJSON,
                effort: effort, label: "live-turn"))
        output.transcript = JSString.trim(output.transcript)
        output.translation = JSString.trim(output.translation)
        if output.isEmpty { output = LiveTurnOutput(transcript: "", translation: "") }
        return output
    }
}
