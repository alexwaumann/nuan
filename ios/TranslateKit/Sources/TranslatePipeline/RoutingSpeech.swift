@_exported import TranslateElevenLabs
import Foundation
import TranslateCore
import TranslateStore

/// The voice a speech call goes to, resolved from `VoicePreferences` and `Settings.voice` once per call.
public struct SpeechRoute: Sendable, Equatable {
    public var provider: VoiceProvider
    /// The Gemini voice name or the ElevenLabs voice id; nil when ElevenLabs has no voice picked.
    public var voice: String?
    /// "Roger · ElevenLabs" / "Achird · Gemini" (stored on the render).
    public var label: String?

    public init(provider: VoiceProvider, voice: String?, label: String?) {
        self.provider = provider
        self.voice = voice
        self.label = label
    }
}

/// Sends speech to Gemini or ElevenLabs as `VoicePreferences.provider` says, read per call (so a
/// change in Settings applies to the next render, in either process). With ElevenLabs selected,
/// a missing key or voice fails with `ElevenLabsMessages.missingKey` / `.missingVoice`; it never
/// falls back to Gemini.
public final class RoutingSpeech: SpeechProvider {
    public let id = "routing"
    public let gemini: any SpeechProvider
    public let elevenLabs: any SpeechProvider
    let preferences: @Sendable () -> VoicePreferences
    let hasElevenLabsKey: @Sendable () -> Bool

    /// - Parameters:
    ///   - preferences: the current preferences (`.defaults` when unreadable).
    ///   - hasElevenLabsKey: whether an ElevenLabs key is stored (read per call).
    public init(
        gemini: any SpeechProvider, elevenLabs: any SpeechProvider,
        preferences: @escaping @Sendable () -> VoicePreferences,
        hasElevenLabsKey: @escaping @Sendable () -> Bool
    ) {
        self.gemini = gemini
        self.elevenLabs = elevenLabs
        self.preferences = preferences
        self.hasElevenLabsKey = hasElevenLabsKey
    }

    /// The route for a render whose Gemini voice is `geminiVoice` (`Settings.voice`).
    public func route(geminiVoice: String) -> SpeechRoute {
        let p = preferences()
        switch p.provider {
        case .gemini:
            return SpeechRoute(provider: .gemini, voice: geminiVoice, label: "\(geminiVoice) · Gemini")
        case .elevenLabs:
            let name = p.elevenLabsVoiceName ?? p.elevenLabsVoiceId
            return SpeechRoute(
                provider: .elevenLabs, voice: p.elevenLabsVoiceId,
                label: name.map { "\(ElevenLabsVoice.shortName(of: $0)) · ElevenLabs" })
        }
    }

    /// The selected provider now.
    public var currentProvider: VoiceProvider { preferences().provider }

    /// Uses the current preferences; for Gemini `request.voice` is kept, for ElevenLabs it is
    /// replaced by the chosen ElevenLabs voice.
    public func synthesize(_ request: SpeechRequest) async throws -> Data {
        try await synthesize(request, route: route(geminiVoice: request.voice))
    }

    /// Speaks with an explicit route (renders resolve the route once; voice samples name the voice).
    public func synthesize(_ request: SpeechRequest, route: SpeechRoute) async throws -> Data {
        switch route.provider {
        case .gemini:
            var r = request
            if let voice = route.voice { r.voice = voice }
            return try await gemini.synthesize(r)
        case .elevenLabs:
            guard hasElevenLabsKey() else { throw ProviderError(ElevenLabsMessages.missingKey) }
            guard let voice = route.voice, VoicePreferences.isValidElevenLabsVoiceId(voice) else {
                throw ProviderError(ElevenLabsMessages.missingVoice)
            }
            var r = request
            r.voice = voice
            return try await elevenLabs.synthesize(r)
        }
    }
}
