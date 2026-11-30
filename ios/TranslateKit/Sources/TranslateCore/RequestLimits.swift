import Foundation

/// Size limits of a model request, shared by the app (`MediaLimits` in TranslateMedia) and the server.
public enum RequestLimits {
    /// Largest request body the model accepts (19.5 MiB).
    public static let maxRequestBytes = 20_447_232
    /// Allowance for everything in a request besides the audio: JSON envelope, system prompt, context.
    public static let defaultRequestOverheadBytes = 256 * 1024
    /// Longest recording, in seconds.
    public static let maxRecordingSeconds: TimeInterval = 600

    /// Size of the request body when `audioByteCount` bytes of audio are inlined as base64.
    public static func estimatedRequestBytes(audioByteCount: Int, overheadBytes: Int = defaultRequestOverheadBytes) -> Int {
        4 * ((audioByteCount + 2) / 3) + overheadBytes
    }

    /// Whether `audioByteCount` bytes of audio fit in one request.
    public static func audioFits(byteCount: Int, overheadBytes: Int = defaultRequestOverheadBytes) -> Bool {
        estimatedRequestBytes(audioByteCount: byteCount, overheadBytes: overheadBytes) <= maxRequestBytes
    }
}
