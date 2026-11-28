import Foundation
import Testing
import TranslateCore
@testable import TranslateElevenLabs

nonisolated(unsafe) private let subscriptionJSON: [String: Any] = [
    "tier": "starter", "character_count": 94, "character_limit": 40000, "status": "active",
    "next_character_count_reset_unix": 1798433275,
]
nonisolated(unsafe) private let voicesPage: [String: Any] = ["voices": [], "has_more": false, "total_count": 0]
private let probeNotFound = StubReply.detail(404, "voice_not_found", "A voice with voice_id 'BetweenPermissionCheck0' was not found.")

@Suite struct AccountTests {
    @Test func subscriptionDecodes() async throws {
        let stub = Stub(replies: [.json(200, subscriptionJSON)])
        let s = try await ElevenLabsAccount(client: stub.makeClient()).subscription()
        #expect(s == ElevenLabsSubscription(tier: "starter", used: 94, limit: 40000, status: "active"))
        #expect(s.planName == "Starter plan")
        #expect(s.usage == "94 of 40,000 credits used this month")
        let r = try #require(stub.requests.first)
        #expect(r.method == "GET")
        #expect(r.url.absoluteString == "https://api.elevenlabs.io/v1/user/subscription")
        #expect(r.header("xi-api-key") == stub.key)
    }

    @Test func validKeyChecksPlanVoicesAndSpeechWithoutGenerating() async throws {
        let stub = Stub(replies: [.json(200, subscriptionJSON), .json(200, voicesPage), probeNotFound])
        let result = await ElevenLabsAccount(client: stub.makeClient(key: .some(nil))).check(key: "  \(stub.key)\n")
        #expect(result == .valid(ElevenLabsSubscription(tier: "starter", used: 94, limit: 40000, status: "active")))
        #expect(result.canSave)
        #expect(result.message == nil)
        let paths = stub.requests.map { "\($0.method) \($0.url.path())" }
        #expect(paths == ["GET /v1/user/subscription", "GET /v2/voices", "POST /v1/text-to-speech/BetweenPermissionCheck0"])
        #expect(stub.requests[1].query("page_size") == "1")
        #expect(stub.requests.allSatisfy { $0.header("xi-api-key") == stub.key }, "the checked key is sent trimmed")
        #expect(stub.sleeps.isEmpty, "no retries")
    }

    @Test func invalidKey() async {
        let stub = Stub(replies: [.detail(401, "invalid_api_key", "Invalid API key")])
        let r = await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key)
        #expect(r == .invalidKey)
        #expect(!r.canSave)
        #expect(r.message == "ElevenLabs didn't accept that key. Check that you copied all of it.")
        #expect(stub.requests.count == 1)
        #expect(await ElevenLabsAccount(client: stub.makeClient()).check(key: "  ") == .invalidKey)
    }

    @Test func missingUserReadStillWorksWithoutAPlan() async {
        let stub = Stub(replies: [
            .detail(401, "missing_permissions", "The API key you used is missing the permission user_read to execute this operation."),
            .json(200, voicesPage), probeNotFound,
        ])
        let r = await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key)
        #expect(r == .valid(nil))
        #expect(r.canSave)
        #expect(r.message?.contains("user: read") == true)
    }

    @Test func missingVoicesRead() async {
        let stub = Stub(replies: [
            .json(200, subscriptionJSON),
            .detail(401, "missing_permissions", "The API key you used is missing the permission voices_read to execute this operation."),
        ])
        let r = await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key)
        #expect(r == .missingPermission("voices_read"))
        #expect(r.message == "This key doesn't have the \u{201C}voices: read\u{201D} permission. Edit the key on elevenlabs.io and allow it.")
        #expect(!r.canSave)
    }

    @Test func missingTextToSpeech() async {
        let stub = Stub(replies: [
            .json(200, subscriptionJSON), .json(200, voicesPage),
            .detail(401, "missing_permissions", "The API key you used is missing the permission text_to_speech to execute this operation."),
        ])
        let r = await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key)
        #expect(r == .missingPermission("text_to_speech"))
        #expect(r.message?.contains("\u{201C}text to speech\u{201D}") == true)
    }

    @Test func plain403OnVoicesNamesTheNeededPermission() async {
        let stub = Stub(replies: [.json(200, subscriptionJSON), .http(403, body: Data())])
        #expect(await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key) == .missingPermission("voices_read"))
    }

    @Test func unexpectedProbeAnswersDoNotBlock() async {
        let stub = Stub(replies: [.json(200, subscriptionJSON), .json(200, voicesPage), .http(422, body: Data())])
        #expect(await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key).canSave)
    }

    @Test func outOfCreditsIsSavedWithANote() async {
        var used = subscriptionJSON
        used["character_count"] = 40000
        let stub = Stub(replies: [.json(200, used), .json(200, voicesPage), probeNotFound])
        let r = await ElevenLabsAccount(client: stub.makeClient()).check(key: stub.key)
        #expect(r == .outOfCredits(ElevenLabsSubscription(tier: "starter", used: 40000, limit: 40000, status: "active")))
        #expect(r.canSave)
        #expect(r.message == "The key works, but you're out of ElevenLabs credits for this month.")
    }

    @Test func offlineRateLimitedAndServerErrors() async {
        let offline = Stub(replies: [.error(.notConnectedToInternet)])
        #expect(await ElevenLabsAccount(client: offline.makeClient()).check(key: offline.key) == .offline)
        #expect(ElevenLabsKeyCheck.offline.message == "Couldn't reach ElevenLabs. Check your connection.")
        let busy = Stub(replies: [.detail(429, "too_many_concurrent_requests", "busy")])
        let r = await ElevenLabsAccount(client: busy.makeClient()).check(key: busy.key)
        #expect(r == .rateLimited)
        #expect(r.canSave)
        let down = Stub(replies: [.http(500, body: Data())])
        let d = await ElevenLabsAccount(client: down.makeClient()).check(key: down.key)
        #expect(d == .failed(status: 500))
        #expect(d.message == "Couldn't check the key right now (ElevenLabs returned error 500). Try again later.")
        #expect(down.requests.count == 1, "the check never retries")
    }
}

@Suite struct VoiceListTests {
    private func voice(_ id: String, _ name: String, _ category: String = "premade", gender: String? = "male") -> [String: Any] {
        var labels: [String: Any] = ["accent": "american", "language": "en", "use_case": "conversational"]
        if let gender { labels["gender"] = gender }
        return ["voice_id": id, "name": name, "category": category, "labels": labels, "preview_url": "https://example.com/x.mp3"]
    }

    @Test func pagesThroughNextPageToken() async throws {
        let stub = Stub(replies: [
            .json(200, ["voices": [voice("CwhRBWXzGAHq8TQ4Fs17", "Roger - Laid-Back, Casual, Resonant")], "has_more": true,
                        "next_page_token": "T1", "total_count": 3]),
            .json(200, ["voices": [voice("cgSgspJ2msm6clMCkdW9", "Jessica - Playful, Bright, Warm", gender: "female"),
                                   voice("Clone0000000000000001", "Alex", "cloned", gender: nil)],
                        "has_more": false, "total_count": 3]),
        ])
        let voices = try await ElevenLabsVoices(client: stub.makeClient()).list()
        #expect(voices.map(\.id) == ["Clone0000000000000001", "cgSgspJ2msm6clMCkdW9", "CwhRBWXzGAHq8TQ4Fs17"])
        #expect(stub.requests.count == 2)
        #expect(stub.requests.allSatisfy { $0.url.path() == "/v2/voices" && $0.query("page_size") == "100" })
        #expect(stub.requests[0].query("next_page_token") == nil)
        #expect(stub.requests[1].query("next_page_token") == "T1")
        let jessica = try #require(voices.first { $0.id == "cgSgspJ2msm6clMCkdW9" })
        #expect(jessica.shortName == "Jessica")
        #expect(jessica.details == "Female · American")
        let clone = try #require(voices.first)
        #expect(clone.isOwn)
        #expect(clone.details == "Your voice · American")
    }

    @Test func stopsWhenTheTokenRepeats() async throws {
        let stub = Stub(replies: [
            .json(200, ["voices": [voice("CwhRBWXzGAHq8TQ4Fs17", "Roger")], "has_more": true, "next_page_token": "SAME"])
        ])
        let voices = try await ElevenLabsVoices(client: stub.makeClient()).list()
        #expect(voices.count == 1)
        #expect(stub.requests.count == 2)
    }

    @Test func skipsMalformedVoicesAndToleratesOddLabels() async throws {
        let stub = Stub(replies: [
            .json(200, ["voices": [
                ["voice_id": "../bad", "name": "Bad"],
                ["name": "No id"],
                ["voice_id": "Ok000000000000000001", "name": "Ok", "labels": ["gender": NSNull(), "accent": "british"]],
            ], "has_more": false])
        ])
        let voices = try await ElevenLabsVoices(client: stub.makeClient()).list()
        #expect(voices.map(\.id) == ["Ok000000000000000001"])
        #expect(voices[0].details == "British")
    }

    @Test func errorsUseTheSharedWording() async {
        let stub = Stub(replies: [.detail(401, "missing_permissions", "The API key you used is missing the permission voices_read to execute this operation.")])
        let e = await caughtError { _ = try await ElevenLabsVoices(client: stub.makeClient()).list() }
        #expect(e?.message == "Your ElevenLabs key doesn't have permission for this (voices: read).")
    }
}
