import Foundation
import TranslateCore

/// A provider's list price for one model from a date on. Token prices are USD per 1M tokens.
public struct PriceEntry: Codable, Sendable, Equatable {
    public var provider: String
    public var model: String
    /// "YYYY-MM-DD" (UTC). The entry applies from this day until a later entry for the same model.
    public var effectiveFrom: String
    public var inputTextPerMillion: Double?
    /// Defaults to `inputTextPerMillion`.
    public var inputAudioPerMillion: Double?
    public var outputTextPerMillion: Double?
    /// Defaults to `outputTextPerMillion`.
    public var outputAudioPerMillion: Double?
    /// Defaults to `outputTextPerMillion` (Gemini bills thinking as output).
    public var thoughtPerMillion: Double?
    /// ElevenLabs: USD per 1,000 characters.
    public var perThousandCharacters: Double?

    public init(
        provider: String, model: String, effectiveFrom: String, inputTextPerMillion: Double? = nil,
        inputAudioPerMillion: Double? = nil, outputTextPerMillion: Double? = nil, outputAudioPerMillion: Double? = nil,
        thoughtPerMillion: Double? = nil, perThousandCharacters: Double? = nil
    ) {
        self.provider = provider
        self.model = model
        self.effectiveFrom = effectiveFrom
        self.inputTextPerMillion = inputTextPerMillion
        self.inputAudioPerMillion = inputAudioPerMillion
        self.outputTextPerMillion = outputTextPerMillion
        self.outputAudioPerMillion = outputAudioPerMillion
        self.thoughtPerMillion = thoughtPerMillion
        self.perThousandCharacters = perThousandCharacters
    }

    /// Paid-tier list prices known when this was written (`config/server.json` repeats them). Audio input
    /// to gemini-4-hydrogen (live turns, voice notes) is listed at the text input price.
    public static let defaults: [PriceEntry] = [
        PriceEntry(
            provider: "gemini", model: "gemini-4-hydrogen", effectiveFrom: "2026-01-01", inputTextPerMillion: 1.50,
            inputAudioPerMillion: 1.50, outputTextPerMillion: 7.50),
        PriceEntry(
            provider: "gemini", model: "gemini-4-neon", effectiveFrom: "2026-01-01", inputTextPerMillion: 3.00,
            outputTextPerMillion: 15.00),
        PriceEntry(
            provider: "gemini", model: "gemini-3.8-flash-tts", effectiveFrom: "2026-01-01", inputTextPerMillion: 0.50,
            outputAudioPerMillion: 9.00),
        PriceEntry(
            provider: "gemini", model: "gemini-3.8-flash-tts", effectiveFrom: "2027-01-01", inputTextPerMillion: 1.00,
            outputAudioPerMillion: 18.00),
        PriceEntry(provider: "elevenlabs", model: "eleven_v4", effectiveFrom: "2026-01-01", perThousandCharacters: 0.08),
        PriceEntry(provider: "elevenlabs", model: "eleven_v4_turbo", effectiveFrom: "2026-01-01", perThousandCharacters: 0.04),
    ]

    /// Start of `effectiveFrom` (UTC), or nil when malformed.
    static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]
        c.month = parts[1]
        c.day = parts[2]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: c), calendar.component(.day, from: date) == parts[2] else { return nil }
        return date
    }

    /// The cost of one call at this price.
    public func cost(of u: ProviderCallUsage) -> Double {
        let perM = 1_000_000.0
        let inText = inputTextPerMillion ?? 0
        let outText = outputTextPerMillion ?? 0
        var total = 0.0
        total += Double(u.inputTextTokens) * inText / perM
        total += Double(u.inputAudioTokens) * (inputAudioPerMillion ?? inText) / perM
        total += Double(u.outputTextTokens) * outText / perM
        total += Double(u.outputAudioTokens) * (outputAudioPerMillion ?? outText) / perM
        total += Double(u.thoughtTokens) * (thoughtPerMillion ?? outText) / perM
        total += Double(u.characters ?? 0) * (perThousandCharacters ?? 0) / 1000
        return total
    }
}

/// Looks up the price in effect for a call.
public struct PriceTable: Sendable {
    private let entries: [(entry: PriceEntry, from: Date)]

    public init(_ entries: [PriceEntry]) {
        self.entries = entries.compactMap { e in PriceEntry.day(e.effectiveFrom).map { (e, $0) } }
            .sorted { $0.from > $1.from }
    }

    /// The newest entry for the model that started on or before `date`.
    public func price(provider: String, model: String, at date: Date) -> PriceEntry? {
        entries.first { $0.entry.provider == provider && $0.entry.model == model && $0.from <= date }?.entry
    }

    /// USD; nil when the model has no price.
    public func cost(of u: ProviderCallUsage) -> Double? {
        price(provider: u.provider, model: u.model, at: u.startedAt)?.cost(of: u)
    }
}
