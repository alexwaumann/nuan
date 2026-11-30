import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One voice in the owner's ElevenLabs account (premade, cloned, designed or from the library).
public struct ElevenLabsVoice: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// "premade", "cloned", "generated", "professional", ...
    public var category: String?
    /// Free-form labels from ElevenLabs: gender, accent, age, language, descriptive, use_case.
    public var labels: [String: String]

    public init(id: String, name: String, category: String? = nil, labels: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.category = category
        self.labels = labels
    }

    /// A voice the owner made (clone or design), shown first.
    public var isOwn: Bool {
        guard let category else { return false }
        return ["cloned", "generated", "professional"].contains(category)
    }

    /// The first part of names like "Roger - Laid-Back, Casual, Resonant".
    public var shortName: String { Self.shortName(of: name) }

    public static func shortName(of name: String) -> String {
        let first = name.components(separatedBy: " - ").first?.trimmingCharacters(in: .whitespaces) ?? name
        return first.isEmpty ? name : first
    }

    /// "Female · American" (plus "Your voice" for clones), for the picker's second line.
    public var details: String {
        var parts: [String] = []
        if isOwn { parts.append(category == "generated" ? "Your designed voice" : "Your voice") }
        for key in ["gender", "accent"] {
            if let v = labels[key]?.trimmingCharacters(in: .whitespaces), !v.isEmpty {
                parts.append(v.replacingOccurrences(of: "_", with: " ").capitalized(with: Locale(identifier: "en_US")))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Own voices first, then by name.
    public static func sorted(_ voices: [ElevenLabsVoice]) -> [ElevenLabsVoice] {
        voices.sorted {
            if $0.isOwn != $1.isOwn { return $0.isOwn }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

/// Lists the account's voices with `GET /v2/voices`, following `next_page_token`.
public struct ElevenLabsVoices: Sendable {
    public static let pageSize = 100
    /// Stops after this many pages (10,000 voices) in case the API keeps saying `has_more`.
    public static let maxPages = 100
    public static let timeout: Duration = .seconds(20)

    let client: ElevenLabsClient

    public init(client: ElevenLabsClient) {
        self.client = client
    }

    /// Every voice (own voices first). Throws `ProviderError` with `ElevenLabsMessages` wording.
    public func list(key: String? = nil) async throws -> [ElevenLabsVoice] {
        var all: [ElevenLabsVoice] = []
        var token: String?
        var seenTokens: Set<String> = []
        for _ in 0..<Self.maxPages {
            var query = [URLQueryItem(name: "page_size", value: String(Self.pageSize))]
            if let token { query.append(URLQueryItem(name: "next_page_token", value: token)) }
            let (data, _) = try await client.request(
                "GET", path: "v2/voices", query: query, timeout: Self.timeout, label: "voices", key: key)
            guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
                throw ProviderError("ElevenLabs returned an unreadable voice list.", retryable: true)
            }
            all += page.voices.compactMap(\.voice)
            guard page.has_more == true, let next = page.next_page_token, !next.isEmpty, seenTokens.insert(next).inserted
            else { break }
            token = next
        }
        var seen: Set<String> = []
        return ElevenLabsVoice.sorted(all.filter { seen.insert($0.id).inserted })
    }

    struct Page: Decodable {
        var voices: [RawVoice]
        var has_more: Bool?
        var next_page_token: String?
    }

    struct RawVoice: Decodable {
        var voice_id: String?
        var name: String?
        var category: String?
        var labels: [String: String]

        enum CodingKeys: String, CodingKey { case voice_id, name, category, labels }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            voice_id = try? c.decodeIfPresent(String.self, forKey: .voice_id)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            category = try? c.decodeIfPresent(String.self, forKey: .category)
            labels = ((try? c.decodeIfPresent([String: String?].self, forKey: .labels)) ?? nil)?.compactMapValues { $0 } ?? [:]
        }

        var voice: ElevenLabsVoice? {
            guard let voice_id, ElevenLabsVoiceID.isValid(voice_id) else { return nil }
            let n = (name ?? "").trimmingCharacters(in: .whitespaces)
            return ElevenLabsVoice(id: voice_id, name: n.isEmpty ? voice_id : n, category: category, labels: labels)
        }
    }
}
