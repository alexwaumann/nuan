import Fluent
import Foundation
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

@Suite struct PrivacyTests {
    /// Strings that appear only in message content: inputs, contact, history and model outputs.
    static let markers = [
        "MARKER-INPUT", "MARKER-CONTACT", "MARKER-NOTES", "MARKER-HISTORY", "MARKER-TRANSCRIPT", "MARKER-GIST",
        "MARKER-RENDER", "MARKER-BACK", "MARKER-AUDIO", "สวัสดี", "วันนี้สนุกมาก", "Chiang Mai",
    ]

    static func contains(_ haystack: Data, _ needle: String) -> Bool {
        haystack.range(of: Data(needle.utf8)) != nil
    }

    @Test func noPlaintextReachesTheDatabaseOrTheLogs() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nuan-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "nuan.sqlite").path
        var tokens: [String] = []
        try await TestServer.with(sqliteFile: file, method: .running(port: 0)) { s in
            let d = try await s.signIn()
            tokens.append(try #require(d.token))
            let audio = AudioUpload(mimeType: "audio/wav", data: Samples.wav(seconds: 1, marker: "MARKER-AUDIO-BYTES"))
            let understand = try await s.run(d, Samples.understand(audio: audio))
            let render = try await s.run(d, Samples.render(speech: VoiceChoice(provider: .gemini, voiceId: "Kore")))
            let failed = try await s.run(d, Samples.understand())  // a third job, left unacknowledged
            #expect(understand.status == .succeeded && render.status == .succeeded && failed.status == .succeeded)

            // The results are there, but only as ciphertext the device can open.
            #expect(try d.open(understand).intent?.gist.contains("MARKER-GIST") == true)
            #expect(try d.open(render).render?.text.contains("MARKER-RENDER") == true)
            #expect(try await JobRecord.query(on: s.app.db).filter(\.$resultCiphertext != nil).count() == 3)

            // Every byte the database holds on disk (main file and journals).
            var bytes = Data()
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
                bytes.append(try Data(contentsOf: dir.appending(path: name)))
            }
            #expect(bytes.count > 0)
            for m in Self.markers {
                #expect(!Self.contains(bytes, m), "\(m) found in the database files")
            }
            // Nothing else was written next to it.
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { $0.hasPrefix("nuan.sqlite") })
            #expect(!FileManager.default.fileExists(atPath: s.dataDirectory.path), "no files in the data directory")
        }

        let logs = LogStore.shared.all.joined(separator: "\n")
        #expect(logs.contains("job_finished"), "the capture works")
        for m in Self.markers + tokens {
            let hits = LogStore.shared.all.filter { $0.contains(m) }
            #expect(hits.isEmpty, "\(m) found in the logs: \(hits.prefix(3).map { String($0.prefix(400)) })")
        }
    }

    @Test func safeLogValuesAreRestrictedToCodes() {
        #expect(SafeLog.Value.code("http_429").description == "http_429")
        #expect(SafeLog.Value.code("hello world").description == "[redacted]")
        #expect(SafeLog.Value.code("สวัสดี").description == "[redacted]")
        #expect(SafeLog.Value.code(String(repeating: "a", count: 65)).description == "[redacted]")
    }

    @Test func decodingErrorsDoNotEchoValues() async throws {
        try await TestServer.with { s in
            let d = try await s.signIn()
            var job = Samples.understand()
            job.understand?.text = nil
            let res = try await s.send(
                .POST, "/v1/jobs", headers: d.headers,
                json: ["id": UUID().uuidString, "kind": "understand", "understand": "MARKER-INPUT"])
            #expect(res.status == .badRequest)
            #expect(!res.body.string.contains("MARKER-INPUT"))
        }
    }
}
