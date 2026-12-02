import Fluent
import Logging
import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

@Suite struct VoiceTests {
    static let ownVoice = "OwnVoice0000000000001"

    @Test func theCatalogPlusThisDevicesGrants() async throws {
        try await TestServer.with { s in
            let owner = try await s.signIn()
            let other = try await s.signIn()
            try await VoiceGrantRecord(
                deviceID: try #require(owner.id), provider: .elevenlabs, voiceID: Self.ownVoice, label: "Owner", createdAt: Date()
            ).create(on: s.app.db)

            let mine = try s.decode(VoicesResponse.self, try await s.send(.GET, "/v1/voices", headers: owner.headers))
            #expect(mine.voices.map(\.voiceId) == ["Kore", "CwhRBWXzGAHq8TQ4Fs17", Self.ownVoice])
            #expect(mine.voices.last?.granted == true)
            #expect(mine.defaultVoice == VoiceChoice(provider: .gemini, voiceId: "Kore"))
            #expect(mine.languages.map(\.code) == ["en", "th", "es"])
            let theirs = try s.decode(VoicesResponse.self, try await s.send(.GET, "/v1/voices", headers: other.headers))
            #expect(theirs.voices.count == 2)
        }
    }

    @Test func onlyAGrantedDeviceCanSpeakWithAnExtraVoice() async throws {
        try await TestServer.with { s in
            let owner = try await s.signIn()
            let other = try await s.signIn()
            try await VoiceGrantRecord(
                deviceID: try #require(owner.id), provider: .elevenlabs, voiceID: Self.ownVoice, label: "Owner", createdAt: Date()
            ).create(on: s.app.db)
            let choice = VoiceChoice(provider: .elevenlabs, voiceId: Self.ownVoice)

            let refused = try await s.create(other, Samples.render(speech: choice))
            #expect(refused.status == .forbidden)
            #expect(s.errorCode(refused) == "voice_not_allowed")

            let result = try owner.open(try await s.run(owner, Samples.render(speech: choice)))
            #expect(result.render?.voice?.label == "Owner · ElevenLabs")
            #expect(s.elevenLabs.calls.first?.voice == Self.ownVoice)
            #expect(s.elevenLabs.calls.first?.tone == .warm)
        }
    }

    @Test func samplesArePreGeneratedAndServedWithoutProviderCalls() async throws {
        try await TestServer.with { s in
            let owner = try await s.signIn()
            try await VoiceGrantRecord(
                deviceID: try #require(owner.id), provider: .elevenlabs, voiceID: Self.ownVoice, label: "Owner", createdAt: Date()
            ).create(on: s.app.db)

            let report = try await SampleGenerator.run(ctx: s.ctx, db: s.app.db, includeGrants: true, force: false)
            // Three voices, one sample per supported language.
            let samples = 3 * Languages.all.count
            #expect(report.generated.count == samples)
            #expect(Set(report.generated.map { $0.split(separator: "/").last.map(String.init) ?? "" }) == Set(Languages.all.map(\.code)))
            #expect(report.failed.isEmpty)
            let again = try await SampleGenerator.run(ctx: s.ctx, db: s.app.db, includeGrants: true, force: false)
            #expect(again.generated.isEmpty && again.skipped.count == samples)
            // The generation is logged as the owner's cost, not a device's.
            let sampleCalls = try await UsageCallRecord.query(on: s.app.db).all()
            #expect(sampleCalls.count == samples && sampleCalls.allSatisfy { $0.jobKind == "sample" && $0.deviceID == nil })

            let providerCalls = s.gemini.calls.count + s.elevenLabs.calls.count
            let voices = try s.decode(VoicesResponse.self, try await s.send(.GET, "/v1/voices", headers: owner.headers))
            let path = try #require(voices.voices.first { $0.voiceId == "Kore" }?.samples["th"])
            let res = try await s.send(.GET, path, headers: owner.headers)
            #expect(res.status == .ok)
            #expect(res.headers.contentType?.subType == "wav")
            #expect(Data(buffer: res.body).prefix(4) == Data("RIFF".utf8))
            #expect(s.gemini.calls.count + s.elevenLabs.calls.count == providerCalls, "no provider call to play a sample")
            #expect(try await UsageCallRecord.query(on: s.app.db).count() == samples, "playing costs nothing")

            let other = try await s.signIn()
            let forbidden = try await s.send(.GET, "/v1/voices/elevenlabs/\(Self.ownVoice)/samples/en", headers: other.headers)
            #expect(forbidden.status == .forbidden)
        }
    }

    @Test func aMissingSampleIsNotGeneratedOnDemand() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            let res = try await s.send(.GET, "/v1/voices/gemini/Kore/samples/en", headers: d.headers)
            #expect(res.status == .notFound)
            #expect(s.errorCode(res) == "sample_missing")
            #expect(s.gemini.calls.isEmpty)
        }
    }
}

@Suite struct HistoryCleanupLogTests {
    @Test func aRefusedDeleteIsAWarningThatNamesTheMissingPermission() {
        _ = LogStore.bootstrap
        let label = "history-cleanup-\(UUID().uuidString)"
        let log = SafeLog(Logger(label: label))
        logHistoryCleanup(.failed(code: "http_401"), log: log)
        logHistoryCleanup(.failed(code: "timeout"), log: log)
        let lines = LogStore.shared.all.filter { $0.hasPrefix(label) }
        #expect(lines.count == 2)
        #expect(lines.first?.contains("warning elevenlabs_history_cleanup") == true)
        #expect(lines.first?.contains("speech_history_write") == true)
        #expect(lines.first?.contains("failed_http_401") == true)
        #expect(lines.last?.contains("speech_history_write") == false)
    }

    @Test func theCatalogsElevenLabsIdsAreTheLiveOnes() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../config/voices.json")
        let catalog = try VoiceCatalog.load(url.standardizedFileURL)
        #expect(catalog.voice(.elevenlabs, "EXAVITQu4vr4xnSDxMaL")?.label == "Sarah")
        #expect(catalog.voice(.elevenlabs, "FGY2WhTYpPnrIDTdsKH5")?.label == "Laura")
        #expect(catalog.problems().isEmpty)
    }
}
