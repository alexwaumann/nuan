/// Model ids used for each kind of call. Supplied per request through a closure so overrides from
/// Settings > Advanced > Models apply without rebuilding the client.
public struct GeminiModels: Sendable, Equatable, Codable {
    public static let defaultReasoning = "gemini-4-hydrogen"
    public static let defaultReasoningSmart = "gemini-4-neon"
    public static let defaultTTS = "gemini-3.8-flash-tts"

    /// The built-in model ids, used until the owner overrides them.
    public static let defaults = GeminiModels()

    public var reasoning: String
    public var reasoningSmart: String
    public var tts: String

    public init(
        reasoning: String = GeminiModels.defaultReasoning,
        reasoningSmart: String = GeminiModels.defaultReasoningSmart,
        tts: String = GeminiModels.defaultTTS
    ) {
        self.reasoning = reasoning
        self.reasoningSmart = reasoningSmart
        self.tts = tts
    }
}
