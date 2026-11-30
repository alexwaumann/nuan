import Fluent
import Foundation
import TranslateCore
import Vapor

struct VoiceView: Content, Equatable {
    var provider: VoiceProviderID
    var voiceId: String
    var label: String
    var description: String?
    var sound: String?
    /// True for a voice granted to this device only.
    var granted: Bool
    /// Language code -> path of a pre-generated sample (only languages that have one).
    var samples: [String: String]
}

struct VoicesResponse: Content, Equatable {
    struct Language: Content, Equatable {
        var code: String
        var name: String
        var nativeName: String
    }

    var languages: [Language]
    var defaultVoice: VoiceChoice
    var voices: [VoiceView]
}

enum VoiceService {
    struct Allowed {
        var label: String
        var granted: Bool
    }

    /// The catalog voice or this device's grant, or nil.
    static func allowedVoice(
        _ provider: VoiceProviderID, _ id: String, device: DeviceRecord, ctx: NuanContext, on db: any Database
    ) async throws -> Allowed? {
        if let v = ctx.catalog.voice(provider, id) { return Allowed(label: v.label, granted: false) }
        let grant = try await VoiceGrantRecord.query(on: db)
            .filter(\.$deviceID == device.requireID())
            .filter(\.$provider == provider.rawValue)
            .filter(\.$voiceID == id)
            .first()
        return grant.map { Allowed(label: $0.label, granted: true) }
    }

    /// `<samples>/<provider>/<voice id>/<lang>.wav`
    static func sampleFile(_ ctx: NuanContext, _ provider: VoiceProviderID, _ voice: String, _ lang: String) -> URL {
        ctx.samplesDirectory.appending(path: provider.rawValue).appending(path: voice).appending(path: "\(lang).wav")
    }

    static func samplePath(_ provider: VoiceProviderID, _ voice: String, _ lang: String) -> String {
        "/v1/voices/\(provider.rawValue)/\(voice)/samples/\(lang)"
    }

    static func samples(_ ctx: NuanContext, _ provider: VoiceProviderID, _ voice: String) -> [String: String] {
        var out: [String: String] = [:]
        for lang in Languages.all where FileManager.default.fileExists(atPath: sampleFile(ctx, provider, voice, lang.code).path) {
            out[lang.code] = samplePath(provider, voice, lang.code)
        }
        return out
    }

    /// `GET /v1/voices`: the catalog plus this device's extra voices.
    static func list(_ req: Request) async throws -> VoicesResponse {
        let ctx = req.nuan
        let deviceID = try req.deviceID
        var voices = ctx.catalog.voices.map { v in
            VoiceView(
                provider: v.provider, voiceId: v.id, label: v.label, description: v.description, sound: v.sound, granted: false,
                samples: samples(ctx, v.provider, v.id))
        }
        let grants = try await VoiceGrantRecord.query(on: req.db).filter(\.$deviceID == deviceID).sort(\.$createdAt).all()
        for g in grants {
            guard let provider = VoiceProviderID(rawValue: g.provider), ctx.catalog.voice(provider, g.voiceID) == nil else { continue }
            voices.append(
                VoiceView(
                    provider: provider, voiceId: g.voiceID, label: g.label, description: nil, sound: nil, granted: true,
                    samples: samples(ctx, provider, g.voiceID)))
        }
        // Voices whose provider is not configured cannot be used.
        voices.removeAll { ctx.providers.speech[$0.provider] == nil }
        return VoicesResponse(
            languages: Languages.all.map { .init(code: $0.code, name: $0.name, nativeName: $0.nativeName) },
            defaultVoice: VoiceChoice(provider: ctx.catalog.defaultVoice.provider, voiceId: ctx.catalog.defaultVoice.id),
            voices: voices)
    }

    /// `GET /v1/voices/:provider/:voice/samples/:lang`: a pre-generated WAV. Never calls a provider.
    static func sample(_ req: Request) async throws -> Response {
        let ctx = req.nuan
        let device = try req.device
        guard let provider = req.parameters.get("provider").flatMap(VoiceProviderID.init(rawValue:)),
            let voice = req.parameters.get("voice"), VoiceCatalog.idProblem(provider, voice) == nil,
            let lang = req.parameters.get("lang"), Languages.all.contains(where: { $0.code == lang })
        else { throw APIError.notFound }
        guard try await allowedVoice(provider, voice, device: device, ctx: ctx, on: req.db) != nil else {
            throw APIError(.forbidden, "voice_not_allowed", "This voice is not available to this device.")
        }
        let file = sampleFile(ctx, provider, voice, lang)
        guard let data = FileManager.default.contents(atPath: file.path) else {
            throw APIError(.notFound, "sample_missing", "No sample for this voice and language yet.")
        }
        var headers = HTTPHeaders()
        headers.contentType = HTTPMediaType(type: "audio", subType: "wav")
        headers.replaceOrAdd(name: .cacheControl, value: "private, max-age=86400")
        return Response(status: .ok, headers: headers, body: .init(data: data))
    }
}
