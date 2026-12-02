import Foundation
import TranslateCore

/// Supplies the model ids for one request, so Settings overrides apply without rebuilding the client.
public typealias GeminiModelsProvider = @Sendable () async -> GeminiModels

/// Structured JSON generation over the Interactions API (port of `GeminiReasoning`).
public struct GeminiReasoning: ReasoningProvider {
    public static let timeout: Duration = .seconds(240)

    public let id = "gemini"
    let client: GeminiClient
    let models: GeminiModelsProvider
    /// Overall deadline of one HTTP attempt.
    let callTimeout: Duration

    /// - Parameter timeout: deadline of one attempt (the live path uses a shorter one).
    public init(client: GeminiClient, models: @escaping GeminiModelsProvider = { .defaults }, timeout: Duration = GeminiReasoning.timeout) {
        self.client = client
        self.models = models
        self.callTimeout = timeout
    }

    public func generateJSON(_ request: StructuredRequest) async throws -> Data {
        guard (try? JSONSerialization.jsonObject(with: request.schemaJSON)) is [String: Any] else {
            throw ProviderError("Invalid response schema (\(request.label))")
        }
        let models = await models()
        let model = request.smart ? models.reasoningSmart : models.reasoning
        let body = Self.body(for: request, models: models)
        guard ProviderUsage.isRecording else {
            return try await Self.parse(client.interact(body, timeout: callTimeout, label: request.label), label: request.label)
        }
        let meter = CallMeter()
        let started = Date()
        let clock = ContinuousClock.now
        func record(_ response: InteractionResponse?, errorCode: String?) {
            let u = response?.usage
            ProviderUsage.record(
                ProviderCallUsage(
                    provider: id, label: request.label, model: model, thinkingLevel: request.effort?.rawValue,
                    inputTextTokens: u?.inputTextTokens ?? 0, inputAudioTokens: u?.inputAudioTokens ?? 0,
                    outputTextTokens: u?.outputTextTokens ?? 0, outputAudioTokens: u?.outputAudioTokens ?? 0,
                    thoughtTokens: u?.thoughtTokens ?? 0, totalTokens: u?.totalTokens ?? 0,
                    audioSeconds: u.flatMap { $0.inputAudioTokens > 0 ? Double($0.inputAudioTokens) / 25 : nil },
                    milliseconds: ProviderUsage.milliseconds(since: clock), attempts: max(1, meter.attempts),
                    outcome: errorCode == nil ? .success : .failure, errorCode: errorCode, startedAt: started))
        }
        let response: InteractionResponse
        do {
            response = try await client.interact(body, timeout: callTimeout, label: request.label, meter: meter)
        } catch {
            record(nil, errorCode: meter.errorCode ?? "error")
            throw error
        }
        do {
            let json = try Self.parse(response, label: request.label)
            record(response, errorCode: nil)
            return json
        } catch {
            // The tokens were spent even though the output is unusable.
            record(response, errorCode: response.outputText.isEmpty ? "no_text" : "invalid_json")
            throw error
        }
    }

    /// The JSON object text of a completed response.
    static func parse(_ response: InteractionResponse, label: String) throws -> Data {
        let text = response.outputText
        guard !text.isEmpty else { throw ProviderError("Model returned no text (\(label))", retryable: true) }
        guard let json = Self.jsonObjectText(text) else {
            throw ProviderError("Model returned invalid JSON (\(label))", retryable: true)
        }
        return json
    }

    static func body(for request: StructuredRequest, models: GeminiModels) -> JSONBody {
        var input: [JSONBody] = [.object([("type", .string("text")), ("text", .string(request.prompt))])]
        if let audio = request.audio {
            input.append(.object([
                ("type", .string("audio")),
                ("data", audio.inlineData.map(JSONBody.base64Data) ?? .base64File(audio.fileURL)),
                ("mime_type", .string(audio.mimeType)),
            ]))
        }
        var members: [(String, JSONBody)] = [
            ("model", .string(request.smart ? models.reasoningSmart : models.reasoning)),
            ("system_instruction", .string(request.system)),
            ("input", .array(input)),
            ("response_format", .object([
                ("type", .string("text")),
                ("mime_type", .string("application/json")),
                ("schema", .raw(request.schemaJSON)),
            ])),
        ]
        if let effort = request.effort {
            members.append(("generation_config", .object([("thinking_level", .string(effort.rawValue))])))
        }
        return .object(members)
    }

    /// `parseJsonText`: trims, drops a ```json fence, and returns the text if it is a JSON object.
    static func jsonObjectText(_ text: String) -> Data? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = t.range(of: #"^```(?:json)?\s*"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(open)
        }
        if let close = t.range(of: #"\s*```$"#, options: .regularExpression) {
            t.removeSubrange(close)
        }
        let data = Data(t.utf8)
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
        return data
    }
}
