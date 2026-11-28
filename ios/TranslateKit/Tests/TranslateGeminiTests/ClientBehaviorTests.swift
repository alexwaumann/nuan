import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini

@Suite struct RetryTests {
    private let ok = Replies.text(#"{"ok":true}"#)

    private func run(_ stub: Stub) async throws -> Data {
        try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest())
    }

    @Test func retriesTwiceOn429ThenSucceeds() async throws {
        let stub = Stub(replies: [Replies.googleError(429, "RESOURCE_EXHAUSTED", "slow down"),
                                  Replies.googleError(429, "RESOURCE_EXHAUSTED", "slow down"), ok])
        let data = try await run(stub)
        #expect(String(decoding: data, as: UTF8.self) == #"{"ok":true}"#)
        #expect(stub.requests.count == 3)
        #expect(stub.sleeps == [.milliseconds(1500), .seconds(4)])
    }

    @Test func givesUpAfterThreeAttemptsOn500() async throws {
        let stub = Stub(replies: [Replies.googleError(500, "INTERNAL", "oops")])
        await expectProviderError("Model API error 500 (understand): INTERNAL: oops", retryable: true) {
            _ = try await run(stub)
        }
        #expect(stub.requests.count == 3)
        #expect(stub.sleeps == [.milliseconds(1500), .seconds(4)])
    }

    @Test func retriesNetworkErrors() async throws {
        let stub = Stub(replies: [.error(.secureConnectionFailed), .error(.networkConnectionLost), ok])
        _ = try await run(stub)
        #expect(stub.requests.count == 3)
    }

    @Test func networkErrorMessageAfterRetries() async throws {
        let stub = Stub(replies: [.error(.badServerResponse)])
        await expectProviderError("Network error calling the model (bad server response)", retryable: true) {
            _ = try await run(stub)
        }
        #expect(stub.requests.count == 3)
    }

    @Test func offlineHasAClearMessage() async throws {
        let stub = Stub(replies: [.error(.notConnectedToInternet)])
        let error = await caughtError { _ = try await run(stub) }
        #expect(error?.message == GeminiMessages.offline)
        #expect(GeminiErrorKind(error!) == .offline)
        #expect(stub.requests.count == 3)
    }

    @Test func urlSessionTimeoutIsRetriedAndLabelled() async throws {
        let stub = Stub(replies: [.error(.timedOut)])
        await expectProviderError("understand timed out", retryable: true) { _ = try await run(stub) }
        #expect(stub.requests.count == 3)
    }

    @Test func overallDeadlineAppliesAndIsRetried() async throws {
        let stub = Stub(replies: [.delayed(.seconds(5), StubReplyBox(ok))])
        let client = stub.makeClient()
        let started = ContinuousClock.now
        await expectProviderError("probe timed out", retryable: true) {
            _ = try await client.interact(.object([("model", .string("m"))]), timeout: .milliseconds(200), label: "probe")
        }
        #expect(ContinuousClock.now - started < .seconds(4))
        #expect(stub.requests.count == 3)
    }

    @Test func retriesFailedStatus() async throws {
        let stub = Stub(replies: [Replies.failedStatus, ok])
        _ = try await run(stub)
        #expect(stub.requests.count == 2)
        #expect(stub.sleeps == [.milliseconds(1500)])
    }

    @Test func failedStatusMessageAfterRetries() async throws {
        let stub = Stub(replies: [Replies.failedStatus])
        await expectProviderError(#"Model returned status "failed" (understand): boom"#, retryable: true) {
            _ = try await run(stub)
        }
        #expect(stub.requests.count == 3)
    }

    @Test func otherIncompleteStatusIsNotRetried() async throws {
        let stub = Stub(replies: [.json(200, ["status": "cancelled"])])
        await expectProviderError(#"Model returned status "cancelled" (understand)"#, retryable: false) {
            _ = try await run(stub)
        }
        #expect(stub.requests.count == 1)
    }

    @Test func noRetryOn400() async throws {
        let stub = Stub(replies: [Replies.googleError(400, "INVALID_ARGUMENT", "Invalid schema")])
        await expectProviderError("Model API error 400 (understand): INVALID_ARGUMENT: Invalid schema", retryable: false) {
            _ = try await run(stub)
        }
        #expect(stub.requests.count == 1)
        #expect(stub.sleeps.isEmpty)
    }

    @Test func nonJSONErrorBodyIsTruncatedTo300() async throws {
        let html = String(repeating: "x", count: 500)
        let stub = Stub(replies: [.http(404, body: Data(html.utf8))])
        await expectProviderError("Model API error 404 (understand): \(String(repeating: "x", count: 300))", retryable: false) {
            _ = try await run(stub)
        }
    }

    @Test func retryAfterIsHonouredUpTo12Seconds() async throws {
        let stub = Stub(replies: [
            Replies.googleError(429, "RESOURCE_EXHAUSTED", "slow", headers: ["Retry-After": "7"]),
            Replies.googleError(503, "UNAVAILABLE", "later", headers: ["Retry-After": "30"]),
            ok,
        ])
        _ = try await run(stub)
        #expect(stub.sleeps == [.seconds(7), .seconds(4)])
    }

    @Test func retryAfterHTTPDate() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let header = formatter.string(from: now.addingTimeInterval(9))
        let response = HTTPURLResponse(url: GeminiClient.interactionsURL, statusCode: 429, httpVersion: nil,
                                       headerFields: ["Retry-After": header])!
        #expect(AttemptFailure.retryAfter(response, now: now) == .seconds(9))
    }

    @Test func injectedDelaysControlTheRetryCount() async throws {
        let stub = Stub(replies: [Replies.googleError(503, "UNAVAILABLE", "x")])
        let client = stub.makeClient(retryDelays: [.zero])
        _ = await caughtError { _ = try await GeminiReasoning(client: client).generateJSON(textRequest()) }
        #expect(stub.requests.count == 2)
    }

    @Test func cancellationStopsRetrying() async throws {
        let stub = Stub(replies: [.delayed(.seconds(10), StubReplyBox(ok))])
        let client = stub.makeClient()
        let task = Task { try await GeminiReasoning(client: client).generateJSON(textRequest()) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(stub.requests.count == 1)
    }
}

@Suite struct GuardAndKeyTests {
    @Test func oversizedBodyIsRejectedBeforeSending() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let big = String(repeating: "a", count: GeminiClient.maxRequestBytes)
        await expectProviderError("Request too large for the model (over 20 MB). Try a shorter recording.", retryable: false) {
            _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest(prompt: big))
        }
        #expect(stub.requests.isEmpty)
        #expect(stub.stagedFiles().isEmpty)
    }

    @Test func oversizedAudioIsRejectedWithoutReadingIt() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let url = stub.tempDir.deletingLastPathComponent().appending(path: "big-\(UUID().uuidString).bin")
        // Sparse 15 MB file: base64 alone is over the limit.
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 15 * 1024 * 1024)
        try handle.close()
        defer { try? FileManager.default.removeItem(at: url) }

        await expectProviderError(GeminiMessages.tooLarge) {
            _ = try await GeminiReasoning(client: stub.makeClient())
                .generateJSON(textRequest(audio: AudioInput(fileURL: url, mimeType: "audio/ogg")))
        }
        #expect(stub.requests.isEmpty)
    }

    @Test func justUnderTheLimitIsSent() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let probe = GeminiReasoning.body(for: textRequest(prompt: ""), models: .defaults)
        guard case .object(var members) = probe else { Issue.record("not an object"); return }
        members.append(("store", .bool(false)))
        let overhead = try JSONBody.object(members).encodedSize()
        let prompt = String(repeating: "a", count: GeminiClient.maxRequestBytes - overhead)
        _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest(prompt: prompt))
        #expect(stub.requests.first?.body.count == GeminiClient.maxRequestBytes)
    }

    @Test(arguments: [nil, "", "  \n"])
    func missingKeyThrowsBeforeAnyRequest(key: String?) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let client = GeminiClient(configuration: config, apiKey: { key })
        let error = await caughtError { _ = try await GeminiReasoning(client: client).generateJSON(textRequest()) }
        #expect(error == ProviderError("Add your Gemini API key in Settings first."))
        #expect(GeminiErrorKind(error!) == .missingKey)
    }

    @Test func keyIsTrimmed() async throws {
        let stub = Stub(replies: [Replies.text(#"{"ok":true}"#)])
        let client = stub.makeClient(key: "  \(stub.key)\n")
        _ = try await GeminiReasoning(client: client).generateJSON(textRequest())
        #expect(stub.requests.first?.headers["x-goog-api-key"] == stub.key)
    }

    @Test(arguments: [
        Replies.googleError(400, "INVALID_ARGUMENT", "API key not valid. Please pass a valid API key.", reason: "API_KEY_INVALID"),
        Replies.googleError(400, "INVALID_ARGUMENT", "API key expired. Please renew the API key."),
        Replies.googleError(403, "PERMISSION_DENIED", "Your API key was reported as leaked. Please use another API key."),
        Replies.googleError(401, "UNAUTHENTICATED", "Request had invalid authentication credentials."),
    ])
    func rejectedKeyHasSettingsMessageAndIsNotRetried(reply: StubReply) async throws {
        let stub = Stub(replies: [reply])
        let error = await caughtError { _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest()) }
        #expect(error == ProviderError("Your Gemini API key was rejected. Update it in Settings."))
        #expect(GeminiErrorKind(error!) == .rejectedKey)
        #expect(stub.requests.count == 1)
    }

    @Test func serviceDisabledKeepsServerMessage() async throws {
        let stub = Stub(replies: [Replies.googleError(403, "PERMISSION_DENIED",
                                                      "Generative Language API has not been used in project 1 before or it is disabled.",
                                                      reason: "SERVICE_DISABLED")])
        let error = await caughtError { _ = try await GeminiReasoning(client: stub.makeClient()).generateJSON(textRequest()) }
        #expect(error?.message == "Model API error 403 (understand): PERMISSION_DENIED: Generative Language API has not been used in project 1 before or it is disabled.")
    }

    @Test func keyNeverAppearsInErrors() async throws {
        let replies: [StubReply] = [
            .http(400, body: Data("bad request for key KEY".utf8)),
            Replies.googleError(400, "INVALID_ARGUMENT", "Invalid value KEY"),
            Replies.googleError(500, "INTERNAL", "KEY broke"),
            .json(200, ["status": "cancelled", "errors": [["message": "KEY"]]]),
            .error(.notConnectedToInternet),
            .error(.timedOut),
        ]
        for template in replies {
            let stub = Stub(replies: [template])
            stub.setReplies([echo(template, key: stub.key)])
            let client = stub.makeClient(retryDelays: [])
            let error = try #require(await caughtError { _ = try await GeminiReasoning(client: client).generateJSON(textRequest()) })
            #expect(!error.message.contains(stub.key), "\(error.message)")
            #expect(!error.localizedDescription.contains(stub.key))
        }
    }

    private func echo(_ reply: StubReply, key: String) -> StubReply {
        // Make the error body echo the key the request was sent with.
        switch reply {
        case .http(let s, let h, let body):
            return .http(s, headers: h, body: Data(String(decoding: body, as: UTF8.self)
                .replacingOccurrences(of: "KEY", with: "\(key)").utf8))
        default: return reply
        }
    }
}
