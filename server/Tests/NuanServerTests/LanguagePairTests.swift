import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

/// Any two supported languages work together in either direction: here a Spanish-speaking owner
/// with a Thai-speaking person, and Spanish as the other person's language.
@Suite struct LanguagePairTests {
    static let spanishOwner = OwnerProfile(lang: "es", gender: .female)
    static let thaiContact = ContactProfile(
        name: "MARKER-CONTACT Mew", lang: "th", gender: .female, relativeAge: .younger, relationship: "friend", origin: "Bangkok")
    static let argentineContact = ContactProfile(
        name: "MARKER-CONTACT Caro", lang: "es", gender: .female, relativeAge: .peer, relationship: "friend", origin: "Buenos Aires")

    @Test func aSpanishOwnerUnderstandsThai() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = CreateJobRequest(
                id: UUID().uuidString, kind: .understand,
                understand: UnderstandJobInput(
                    direction: .understand, owner: Self.spanishOwner, sourceLang: "th", targetLang: "es", text: "สวัสดี",
                    contact: Self.thaiContact))
            let view = try await s.run(d, job)
            #expect(view.status == .succeeded)
            let call = try #require(s.reasoning.calls.first { $0.label == "understand" })
            #expect(call.system.contains("You are an expert interpreter between Thai and Spanish"))
            #expect(call.system.contains("Write gist, speechActs[].content, emotion.evidence, implied, culturalNotes, mustPreserve, ambiguities readings and literalTranslation in Spanish."))
            #expect(call.system.contains("Reading Thai messages"))
        }
    }

    @Test func aSpanishOwnerRepliesInThai() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = CreateJobRequest(
                id: UUID().uuidString, kind: .render,
                render: RenderJobInput(
                    direction: .reply, owner: Self.spanishOwner, targetLang: "th", intent: Samples.intent, contact: Self.thaiContact,
                    tone: .auto, register: .casual))
            let view = try await s.run(d, job)
            #expect(view.status == .succeeded)
            let call = try #require(s.reasoning.calls.first { $0.label == "render" })
            #expect(call.system.contains("You write messages in Thai"))
            #expect(call.system.contains("non-native Thai user whose own language is Spanish"))
            #expect(call.system.contains("The speaker is FEMALE"))
        }
    }

    @Test func repliesIntoSpanishFollowTheContactsVariety() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let job = CreateJobRequest(
                id: UUID().uuidString, kind: .render,
                render: RenderJobInput(
                    direction: .reply, owner: Samples.owner, targetLang: "es-AR", intent: Samples.intent, contact: Self.argentineContact,
                    tone: .auto, register: .casual))
            let view = try await s.run(d, job)
            #expect(view.status == .succeeded)
            let call = try #require(s.reasoning.calls.first { $0.label == "render" })
            #expect(call.system.contains("You write messages in Spanish"))
            #expect(call.system.contains("Address them as VOS"))
            #expect(call.system.contains("Spanish has national standards"))
        }
    }

    @Test func liveTurnsWorkForASpanishOwnerAndAThaiPerson() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            var body = Samples.liveTurn(speaker: .owner, register: .polite)
            body.owner = Self.spanishOwner
            let res = try await s.send(.POST, "/v1/live/turns", headers: d.headers, json: body)
            #expect(res.status == .ok, "\(res.body.string)")
            let answer = try s.decode(LiveTurnResponse.self, res)
            #expect(answer.sourceLang == "es" && answer.targetLang == "th")
            let call = try #require(s.reasoning.calls.last)
            #expect(call.system.contains("speaking Spanish to MARKER-CONTACT Fah"))
            #expect(call.system.contains("The speaker is a woman: female speech only"))

            // The Thai person's turn goes into the owner's Spanish.
            var theirs = Samples.liveTurn(speaker: .other)
            theirs.owner = Self.spanishOwner
            let back = try s.decode(LiveTurnResponse.self, try await s.send(.POST, "/v1/live/turns", headers: d.headers, json: theirs))
            #expect(back.sourceLang == "th" && back.targetLang == "es")
            #expect(try #require(s.reasoning.calls.last).system.contains("Spoken Spanish, the way a native speaker would say it"))
        }
    }

    @Test func aSpanishPersonAcrossTheTableGetsTheirVariety() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            var body = Samples.liveTurn(speaker: .owner)
            body.other.lang = "es-MX"
            body.other.origin = "Buenos Aires"
            let answer = try s.decode(LiveTurnResponse.self, try await s.send(.POST, "/v1/live/turns", headers: d.headers, json: body))
            #expect(answer.sourceLang == "en" && answer.targetLang == "es")
            #expect(try #require(s.reasoning.calls.last).system.contains("address the listener as vos"))
        }
    }
}
