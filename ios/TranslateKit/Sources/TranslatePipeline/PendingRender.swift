import Foundation
import TranslateCore
import TranslateStore

/// What `pendingRenderJSON` holds: Core's `RenderRequest` plus whether it is the automatic render
/// requested when a reply was created. The extra `auto` key is ignored by `MessageRow.pendingRender`,
/// so the Store's typed accessor still decodes it.
struct PendingRender: Codable, Sendable, Equatable {
    var targetLang: String
    var tone: ToneChoice
    var register: Register?
    var wantAudio: Bool?
    var smart: Bool
    /// The render requested when a reply was created: skipped under `confirmIntentFirst`, and its
    /// failure reads "Automatic render failed: ...".
    var auto: Bool?

    init(_ request: RenderRequest, auto: Bool) {
        targetLang = request.targetLang
        tone = request.tone
        register = request.register
        wantAudio = request.wantAudio
        smart = request.smart
        self.auto = auto ? true : nil
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        targetLang = try c.decode(String.self, forKey: .targetLang)
        tone = try c.decode(ToneChoice.self, forKey: .tone)
        register = try c.decodeIfPresent(Register.self, forKey: .register)
        wantAudio = try c.decodeIfPresent(Bool.self, forKey: .wantAudio)
        smart = try c.decodeIfPresent(Bool.self, forKey: .smart) ?? false
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto)
    }

    var isAuto: Bool { auto == true }

    var request: RenderRequest {
        RenderRequest(targetLang: targetLang, tone: tone, register: register, wantAudio: wantAudio, smart: smart)
    }

    var json: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Plain strings, enums and bools: encoding cannot fail.
        return String(decoding: (try? enc.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }

    /// The row's pending render, or nil.
    static func of(_ row: MessageRow) -> PendingRender? {
        guard let json = row.pendingRenderJSON else { return nil }
        if let p = try? JSONDecoder().decode(PendingRender.self, from: Data(json.utf8)) { return p }
        return row.pendingRender.map { PendingRender($0, auto: false) }
    }
}
