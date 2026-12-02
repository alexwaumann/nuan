import Foundation

/// A national or regional standard of Spanish: how people address each other and which everyday
/// words they use. Nuan picks one from the contact's origin (free text such as "Mexico City" or
/// "Madrid") and writes in it; with no origin it writes `SpanishProfile.defaultVariety`.
///
/// These are standards, not dialects: the owner is a non-native speaker, so the prompts ask for
/// the everyday Spanish an educated local writes, never for slang or accent spellings.
public struct SpanishVariety: Sendable, Hashable {
    public enum ID: String, Sendable, CaseIterable, Hashable {
        case neutral, spain, mexico, rioplatense, chile, colombia, costaRica, centralAmerica, caribbean, andean
    }

    /// The informal singular "you".
    public enum Informal: String, Sendable, Hashable {
        case tu, vos
    }

    public let id: ID
    /// How the prompts name it: "the Spanish of Spain".
    public let label: String
    public let informal: Informal
    /// Whether informal plural "you" is vosotros (only Spain); elsewhere it is ustedes.
    public let usesVosotros: Bool
    /// How people there use tú, vos and usted, beyond the register rules.
    public let addressNotes: String
    /// Everyday words to prefer and words to avoid there.
    public let vocabulary: String
    /// Folded (lowercase, no accents) country names and demonyms; they outrank cities.
    let countries: [String]
    /// Folded city and region names that are not also common elsewhere.
    let cities: [String]

    private static let avoidSpain =
        "Avoid Spain-only words and forms (vosotros, vale for OK, tío/tía for dude, guay, móvil, ordenador, coche, conducir, coger: in much of Latin America coger is vulgar, use agarrar or tomar)."

    public static let neutral = SpanishVariety(
        id: .neutral, label: "neutral Latin American Spanish", informal: .tu, usesVosotros: false,
        addressNotes: "tú for people you are close to, usted for respect and distance, ustedes for any plural; Latin America uses usted more readily than Spain with older people and people you don't know.",
        vocabulary: "Use everyday words understood across Latin America (celular, computadora, carro or auto, manejar, lindo, ¿está bien?). \(avoidSpain) Avoid slang tied to one country (güey, che, parce, chévere, pana).",
        countries: [], cities: [])

    public static let spain = SpanishVariety(
        id: .spain, label: "the Spanish of Spain", informal: .tu, usesVosotros: true,
        addressNotes: "In Spain tú is normal with almost everyone you know, colleagues and many strangers of a similar age; usted is kept for clearly formal situations and elderly people. Plural you is vosotros (os, vuestro) between friends, ustedes only when formal. Today's events take the present perfect (hoy he ido, ¿has comido?).",
        vocabulary: "Use Spain's everyday words: móvil, ordenador, coche, conducir, vale (OK), quedar (to meet up), ¿qué tal?. Avoid Latin American–only words (celular, carro, computadora, platicar, ahorita, manejar, ¿mande?); they read as foreign there.",
        countries: ["spain", "espana", "spaniard"],
        cities: [
            "madrid", "barcelona", "valencia", "sevilla", "seville", "malaga", "bilbao", "zaragoza", "mallorca", "majorca",
            "ibiza", "canarias", "canary islands", "tenerife", "gran canaria", "andalucia", "andalusia", "catalonia",
            "cataluna", "catalunya", "galicia", "asturias", "alicante", "salamanca", "pamplona", "san sebastian", "donostia",
            "murcia", "valladolid", "cadiz", "granada", "basque country", "pais vasco",
        ])

    public static let mexico = SpanishVariety(
        id: .mexico, label: "Mexican Spanish", informal: .tu, usesVosotros: false,
        addressNotes: "tú between friends and partners; Mexicans use usted readily with elders, in-laws and in service situations. Diminutives are frequent and warm (ahorita, un cafecito, un ratito).",
        vocabulary: "Use Mexican everyday words: celular, carro, computadora, platicar, manejar, ¡qué padre! (great) in casual registers. \(avoidSpain)",
        countries: ["mexico", "mexican", "mexicano", "mexicana"],
        cities: [
            "cdmx", "ciudad de mexico", "guadalajara", "monterrey", "puebla", "tijuana", "cancun", "oaxaca", "yucatan", "queretaro",
            "chihuahua", "veracruz", "acapulco", "chiapas", "sinaloa", "culiacan", "jalisco", "toluca", "aguascalientes",
            "san luis potosi", "morelia", "hermosillo", "mazatlan", "playa del carmen", "ciudad juarez",
        ])

    public static let rioplatense = SpanishVariety(
        id: .rioplatense, label: "Rioplatense Spanish (Argentina, Uruguay, Paraguay)", informal: .vos, usesVosotros: false,
        addressNotes: "Everyone you would call tú elsewhere is vos here, in writing too (vos sos, tenés, querés, podés, vení, decime); tú sounds foreign or put-on. Plural you is ustedes.",
        vocabulary: "Use the region's everyday words: celular, auto, computadora, manejar, dale (OK), lindo. \(avoidSpain)",
        countries: [
            "argentina", "argentine", "argentinian", "argentino", "uruguay", "uruguayan", "uruguayo", "uruguaya", "paraguay",
            "paraguayan", "paraguayo", "paraguaya",
        ],
        cities: [
            "buenos aires", "rosario", "mendoza", "la plata", "mar del plata", "patagonia", "bariloche", "porteno", "portena",
            "montevideo", "punta del este", "asuncion",
        ])

    public static let chile = SpanishVariety(
        id: .chile, label: "Chilean Spanish", informal: .tu, usesVosotros: false,
        addressNotes: "Write tú. Chilean voseo verb forms (¿cómo estái?, ¿querís?) are casual local speech; don't use them coming from a non-native. Usted for elders and formal situations.",
        vocabulary: "Use Chilean everyday words: celular, auto, computador, ya (OK). \(avoidSpain)",
        countries: ["chile", "chilean", "chileno", "chilena"],
        cities: ["santiago de chile", "valparaiso", "vina del mar", "antofagasta", "punta arenas"])

    public static let colombia = SpanishVariety(
        id: .colombia, label: "Colombian Spanish", informal: .tu, usesVosotros: false,
        addressNotes: "Many Colombians use usted even with friends, partners and family as a warm form, and vos is common in Medellín and Cali; tú is also normal and safe in writing. Usted here does not necessarily mean distance.",
        vocabulary: "Use Colombian everyday words: celular, carro, computador, listo (OK), con mucho gusto. \(avoidSpain)",
        countries: ["colombia", "colombian", "colombiano", "colombiana"],
        cities: ["bogota", "medellin", "barranquilla", "bucaramanga", "pereira", "manizales", "santa marta", "paisa"])

    public static let costaRica = SpanishVariety(
        id: .costaRica, label: "Costa Rican Spanish", informal: .tu, usesVosotros: false,
        addressNotes: "Costa Ricans use usted widely, even with friends and family, and vos among close friends; tú is understood and fine. Usted here does not necessarily mean distance.",
        vocabulary: "Use everyday words such as celular, carro, compu; ¡pura vida! is a common friendly phrase. \(avoidSpain)",
        countries: ["costa rica", "costa rican", "costarricense", "tico", "tica"],
        cities: [])

    public static let centralAmerica = SpanishVariety(
        id: .centralAmerica, label: "Central American Spanish (Guatemala, Honduras, El Salvador, Nicaragua)", informal: .tu,
        usesVosotros: false,
        addressNotes: "Vos is the everyday informal form between friends in speech, and tú is common and natural in writing. Write tú unless the recent conversation shows the contact writing vos to the owner; then answer with vos (vos sos, tenés, querés).",
        vocabulary: "Use everyday words such as celular, carro, platicar. \(avoidSpain)",
        countries: [
            "guatemala", "guatemalan", "guatemalteco", "guatemalteca", "honduras", "honduran", "hondureno", "hondurena",
            "el salvador", "salvadoran", "salvadoreno", "salvadorena", "nicaragua", "nicaraguan", "nicaraguense",
        ],
        cities: ["quetzaltenango", "xela", "tegucigalpa", "san pedro sula", "san salvador", "managua"])

    public static let caribbean = SpanishVariety(
        id: .caribbean, label: "Caribbean Spanish (Cuba, Puerto Rico, Dominican Republic, Venezuela, Panama)", informal: .tu,
        usesVosotros: false,
        addressNotes: "tú is the norm, also with many people one is not close to; usted for elders and formal situations.",
        vocabulary: "Use everyday words such as celular, carro, computadora (guagua is a bus in Cuba, Puerto Rico and the Dominican Republic). \(avoidSpain)",
        countries: [
            "cuba", "cuban", "cubano", "cubana", "puerto rico", "puerto rican", "puertorriqueno", "puertorriquena", "boricua",
            "dominican republic", "republica dominicana", "dominican", "dominicano", "dominicana", "venezuela", "venezuelan",
            "venezolano", "venezolana", "panama", "panamanian", "panameno", "panamena",
        ],
        cities: ["havana", "la habana", "habana", "santo domingo", "punta cana", "caracas", "maracaibo"])

    public static let andean = SpanishVariety(
        id: .andean, label: "Andean Spanish (Peru, Ecuador, Bolivia)", informal: .tu, usesVosotros: false,
        addressNotes: "tú among friends; usted is common and expected with elders and people one does not know well.",
        vocabulary: "Use everyday words such as celular, carro or auto, computadora. \(avoidSpain)",
        countries: [
            "peru", "peruvian", "peruano", "peruana", "ecuador", "ecuadorian", "ecuatoriano", "ecuatoriana", "bolivia", "bolivian",
            "boliviano", "boliviana",
        ],
        cities: ["lima", "cusco", "cuzco", "arequipa", "quito", "guayaquil", "la paz", "cochabamba"])

    public static let all: [SpanishVariety] = [
        neutral, spain, mexico, rioplatense, chile, colombia, costaRica, centralAmerica, caribbean, andean,
    ]

    // MARK: Reading the origin

    /// What the contact's origin says about the variety.
    public enum Resolution: Sendable, Hashable {
        /// No origin given.
        case none
        /// The origin names a place this table knows.
        case matched(SpanishVariety)
        /// An origin was given but names no place the table knows (another country, a small town...).
        case unrecognized
    }

    /// Words that introduce where someone grew up, which beats where they live now
    /// ("Madrid, originally from Rosario" is Rioplatense).
    private static let originMarkers = [
        "originally", "originaly", "born", "grew up", "raised", "originario", "originaria", "originalmente", "nacio",
        "nacido", "nacida", "naci", "creci", "de origen",
    ]

    /// Reads free text such as "Mexico City", "lives in Madrid, from Buenos Aires" or "Bogotá".
    /// Country names outrank city names (so "Valencia, Venezuela" is Venezuela); among matches of
    /// the same kind, the first one after an origin marker ("originally from") wins, else the first.
    public static func resolve(origin: String?) -> Resolution {
        let text = fold(origin ?? "")
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return .none }
        // "New Mexico" is in the United States.
        let padded = " " + text.replacingOccurrences(of: "new mexico", with: "new_mexico") + " "
        var countryHits: [(at: Int, variety: SpanishVariety)] = []
        var cityHits: [(at: Int, variety: SpanishVariety)] = []
        for v in all {
            for k in v.countries { if let at = position(of: k, in: padded) { countryHits.append((at, v)) } }
            for k in v.cities { if let at = position(of: k, in: padded) { cityHits.append((at, v)) } }
        }
        let hits = (countryHits.isEmpty ? cityHits : countryHits).sorted { $0.at < $1.at }
        guard let first = hits.first else { return .unrecognized }
        let marker = originMarkers.compactMap { position(of: $0, in: padded) }.min()
        if let marker, let afterMarker = hits.first(where: { $0.at > marker }) { return .matched(afterMarker.variety) }
        return .matched(first.variety)
    }

    /// The variety to write in for an origin: the matched one, else the default.
    public static func forOrigin(_ origin: String?) -> SpanishVariety {
        if case .matched(let v) = resolve(origin: origin) { return v }
        return SpanishProfile.defaultVariety
    }

    /// Lowercase, accents removed, everything but letters and digits turned into single spaces.
    static func fold(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// Position of a whole-word phrase in " text " (padded with spaces).
    private static func position(of phrase: String, in padded: String) -> Int? {
        guard let r = padded.range(of: " \(phrase) ") else { return nil }
        return padded.distance(from: padded.startIndex, to: r.lowerBound)
    }
}

/// How the speaker addresses the contact in Spanish.
public enum SpanishAddress: String, Sendable, Hashable, CaseIterable {
    case tu, vos, usted

    /// The form for a register, the contact's age relative to the speaker and the variety. Intimate and casual: the variety's informal form. Formal: usted. Polite: in Spain,
    /// usted only for an older contact; in Colombia and Costa Rica, where usted is common even
    /// between friends, usted; elsewhere usted unless the contact is a peer or younger.
    public static func choose(register: Register, relativeAge: RelativeAge, variety: SpanishVariety) -> SpanishAddress {
        let informal: SpanishAddress = variety.informal == .vos ? .vos : .tu
        switch register {
        case .intimate, .casual:
            return informal
        case .formal:
            return .usted
        case .polite:
            switch variety.id {
            case .spain:
                return relativeAge == .older ? .usted : informal
            case .colombia, .costaRica:
                return .usted
            default:
                return relativeAge == .peer || relativeAge == .younger ? informal : .usted
            }
        }
    }

    /// The rule as the prompts state it.
    func rule(_ variety: SpanishVariety) -> String {
        let plural = variety.usesVosotros ? "vosotros (os, vuestro) between friends, ustedes when formal" : "ustedes (never vosotros)"
        switch self {
        case .tu:
            return "Address them as TÚ: te, ti, tu/tus and tú verb forms (¿quieres?, ven, ¿puedes?). Plural you: \(plural)."
        case .vos:
            return "Address them as VOS with its own verb forms (vos sos, tenés, querés, podés, vení, decime); te and tu/tus stay (te quiero, tu casa). Never mix in tú forms (tú eres, tienes). Plural you: ustedes."
        case .usted:
            return "Address them as USTED: third-person verbs, le/lo/la and su/sus (¿Cómo está?, ¿Le parece bien?, su mensaje). Never mix in te, tu or tú forms in the same message (a common learner slip). Plural you: ustedes."
        }
    }
}
