import Foundation
import TranslateCore

/// Text to speech over the Interactions API (port of `GeminiSpeech`). Always returns a WAV file.
public struct GeminiSpeech: SpeechProvider {
    public static let timeout: Duration = .seconds(180)

    public let id = "gemini"
    let client: GeminiClient
    let models: GeminiModelsProvider

    public init(client: GeminiClient, models: @escaping GeminiModelsProvider = { .defaults }) {
        self.client = client
        self.models = models
    }

    public func synthesize(_ request: SpeechRequest) async throws -> Data {
        let model = await models().tts
        let body = Self.body(for: request, model: model)
        guard ProviderUsage.isRecording else {
            return try Self.wav(from: await client.interact(body, timeout: Self.timeout, label: "speech"))
        }
        let meter = CallMeter()
        let started = Date()
        let clock = ContinuousClock.now
        func record(_ response: InteractionResponse?, wav: Data?, errorCode: String?) {
            let u = response?.usage
            var seconds = wav.flatMap(WAV.durationSeconds)
            if seconds == nil, let u, u.outputAudioTokens > 0 { seconds = Double(u.outputAudioTokens) / 25 }
            ProviderUsage.record(
                ProviderCallUsage(
                    provider: id, label: "speech", model: model, inputTextTokens: u?.inputTextTokens ?? 0,
                    inputAudioTokens: u?.inputAudioTokens ?? 0, outputTextTokens: u?.outputTextTokens ?? 0,
                    outputAudioTokens: u?.outputAudioTokens ?? 0, thoughtTokens: u?.thoughtTokens ?? 0,
                    totalTokens: u?.totalTokens ?? 0, audioSeconds: seconds,
                    milliseconds: ProviderUsage.milliseconds(since: clock), attempts: max(1, meter.attempts),
                    outcome: errorCode == nil ? .success : .failure, errorCode: errorCode, startedAt: started))
        }
        let response: InteractionResponse
        do {
            response = try await client.interact(body, timeout: Self.timeout, label: "speech", meter: meter)
        } catch {
            record(nil, wav: nil, errorCode: meter.errorCode ?? "error")
            throw error
        }
        do {
            let wav = try Self.wav(from: response)
            record(response, wav: wav, errorCode: nil)
            return wav
        } catch {
            record(response, wav: nil, errorCode: "no_audio")
            throw error
        }
    }

    static func wav(from response: InteractionResponse) throws -> Data {
        guard let audio = response.outputAudio, let bytes = Data(base64Encoded: audio.data, options: .ignoreUnknownCharacters)
        else { throw ProviderError("Speech model returned no audio") }
        return try WAV.normalize(bytes, mimeType: audio.mimeType)
    }

    static func body(for request: SpeechRequest, model: String) -> JSONBody {
        .object([
            ("model", .string(model)),
            ("input", .array([
                .object([
                    ("type", .string("user_input")),
                    ("content", .array([
                        .object([
                            ("type", .string("text")),
                            ("text", .string(request.text)),
                            ("annotations", .array([
                                .object([("type", .string("speech_metadata")), ("style", .string(request.style))]),
                            ])),
                        ]),
                    ])),
                ]),
            ])),
            ("response_format", .object([("type", .string("audio"))])),
            ("generation_config", .object([
                ("speech_config", .array([.object([("voice", .string(request.voice))])])),
            ])),
        ])
    }
}

/// WAV handling for speech output.
public enum WAV {
    /// Returns `data` unchanged when it is already a WAV file; wraps raw 16-bit PCM
    /// (`audio/L16;rate=24000`, `audio/pcm`, ...) in a WAV header using the rate and channel count
    /// from the mime type (defaults 24000 Hz, mono). Gemini's L16 output is little-endian, which is
    /// what WAV expects, so samples are not swapped.
    public static func normalize(_ data: Data, mimeType: String) throws -> Data {
        if data.starts(with: Data("RIFF".utf8)) { return data }
        let parts = mimeType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let type = parts.first ?? ""
        guard ["audio/l16", "audio/pcm", "audio/raw", "audio/x-pcm"].contains(type) || type.hasPrefix("audio/pcm") else {
            throw ProviderError("Speech model returned audio in an unsupported format (\(type.isEmpty ? "unknown" : type))")
        }
        var rate = 24_000
        var channels = 1
        for param in parts.dropFirst() {
            let kv = param.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let value = Int(kv[1]), value > 0 else { continue }
            if kv[0] == "rate" { rate = value }
            if kv[0] == "channels" { channels = value }
        }
        return wrapPCM16(data, sampleRate: rate, channels: channels)
    }

    /// Duration of a PCM WAV file from its header (`fmt ` byte rate and `data` size), or nil.
    public static func durationSeconds(_ data: Data) -> Double? {
        let bytes = [UInt8](data.prefix(4096))
        guard bytes.count >= 12, bytes[0..<4] == [0x52, 0x49, 0x46, 0x46], bytes[8..<12] == [0x57, 0x41, 0x56, 0x45] else {
            return nil
        }
        func u32(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        var i = 12
        var byteRate = 0
        while i + 8 <= bytes.count {
            let id = String(decoding: bytes[i..<i + 4], as: UTF8.self)
            let size = u32(i + 4)
            if id == "fmt ", i + 20 <= bytes.count { byteRate = u32(i + 16) }
            if id == "data" {
                guard byteRate > 0 else { return nil }
                // The header may claim more than the file holds (streamed WAV): use what is there.
                let available = data.count - (i + 8)
                return Double(min(size, available)) / Double(byteRate)
            }
            i += 8 + size + (size & 1)
        }
        return nil
    }

    /// A canonical 44-byte RIFF/WAVE header followed by the samples (16-bit little-endian PCM).
    public static func wrapPCM16(_ pcm: Data, sampleRate: Int, channels: Int) -> Data {
        let blockAlign = channels * 2
        let payload = pcm.prefix(pcm.count - pcm.count % blockAlign)
        var out = Data(capacity: 44 + payload.count)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(truncatingIfNeeded: v).littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); u32(36 + payload.count)
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1)  // PCM
        u16(channels); u32(sampleRate); u32(sampleRate * blockAlign); u16(blockAlign); u16(16)
        out.append(contentsOf: Array("data".utf8)); u32(payload.count)
        out.append(payload)
        return out
    }
}
