import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini

@Suite struct KeyValidatorTests {
    private func validate(_ reply: StubReply, model: String = "gemini-4-hydrogen") async -> (KeyValidationResult, Stub) {
        let stub = Stub(replies: [reply])
        let result = await GeminiKeyValidator(client: stub.makeClient()).validate(key: stub.key, model: model)
        return (result, stub)
    }

    @Test func validKeyRequestShape() async throws {
        let (result, stub) = await validate(.json(200, ["name": "models/gemini-4-hydrogen"]))
        #expect(result == .valid)
        #expect(result.canSave && result.message == nil)
        let req = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(req.method == "GET")
        #expect(req.url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-hydrogen")
        #expect(req.headers["x-goog-api-key"] == stub.key)
        #expect(!req.url.absoluteString.contains(stub.key))
    }

    @Test func modelsPrefixIsAccepted() async throws {
        let (_, stub) = await validate(.json(200, [:]), model: "models/custom-1")
        #expect(stub.requests.first?.url.path == "/v1beta/models/custom-1")
    }

    @Test(arguments: [
        Replies.googleError(400, "INVALID_ARGUMENT", "API key not valid. Please pass a valid API key.", reason: "API_KEY_INVALID"),
        Replies.googleError(401, "UNAUTHENTICATED", "Request had invalid authentication credentials."),
        Replies.googleError(403, "PERMISSION_DENIED", "Your API key was reported as leaked. Please use another API key."),
    ])
    func invalidKey(reply: StubReply) async {
        let (result, stub) = await validate(reply)
        #expect(result == .invalidKey)
        #expect(!result.canSave)
        #expect(result.message == "Google didn't accept that key. Check that you copied all of it.")
        #expect(stub.requests.count == 1)
    }

    @Test func forbidden() async {
        let (result, _) = await validate(Replies.googleError(403, "PERMISSION_DENIED",
                                                            "Generative Language API has not been used in project 1",
                                                            reason: "SERVICE_DISABLED"))
        #expect(result == .apiNotEnabled)
        #expect(!result.canSave)
        #expect(result.message == "This key can't use the Gemini API. Enable the Generative Language API for its Google Cloud project.")
    }

    @Test func modelNotFound() async {
        let (result, _) = await validate(Replies.googleError(404, "NOT_FOUND", "models/x is not found"), model: "gemini-4-hydrogen")
        #expect(result == .modelUnavailable(model: "gemini-4-hydrogen"))
        #expect(!result.canSave)
        #expect(result.message == "This key can't use the model the app needs (gemini-4-hydrogen).")
    }

    @Test func rateLimitedStillSaves() async {
        let (result, stub) = await validate(Replies.googleError(429, "RESOURCE_EXHAUSTED", "quota"))
        #expect(result == .rateLimited)
        #expect(result.canSave)
        #expect(result.message == "The key works but is over its rate limit right now.")
        #expect(stub.requests.count == 1, "no retries while validating")
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost, .secureConnectionFailed])
    func offline(code: URLError.Code) async {
        let (result, _) = await validate(.error(code))
        #expect(result == .offline)
        #expect(!result.canSave)
        #expect(result.message == "Couldn't reach Google. Check your connection.")
    }

    @Test func serverError() async {
        let (result, stub) = await validate(Replies.googleError(503, "UNAVAILABLE", "busy"))
        #expect(result == .failed(status: 503))
        #expect(!result.canSave)
        #expect(result.message == "Couldn't check the key right now (Google returned error 503). Try again later.")
        #expect(stub.requests.count == 1)
    }

    @Test func emptyKeyIsInvalidWithoutARequest() async {
        let result = await GeminiKeyValidator().validate(key: "  \n")
        #expect(result == .invalidKey)
    }
}
