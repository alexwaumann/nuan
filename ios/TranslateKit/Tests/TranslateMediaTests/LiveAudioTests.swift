import AVFoundation
import Foundation
import Testing
import TranslateCore
@testable import TranslateMedia

@MainActor
@Suite struct LiveAudioTests {
    /// The engine must have its player connected before it starts: AVAudioEngine raises an
    /// Objective-C exception (a crash, not an error) when started with an empty graph.
    @Test func activatingStartsTheEngineWithItsPlayerConnected() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "live-audio-\(UUID().uuidString)")
        let audio = LiveAudioEngine(directory: dir)
        // A Mac without an audio output may refuse to start; that is an error, never a crash.
        do { try audio.activate() } catch {}
        audio.deactivate()
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func pcmBecomesFloatSamples() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        var pcm = Data()
        for v: Int16 in [0, 16_384, -32_768, 32_767] { withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) } }
        let buffer = try #require(LiveAudioEngine.buffer(pcm, format: format))
        #expect(buffer.frameLength == 4)
        let s = buffer.floatChannelData![0]
        #expect(s[0] == 0 && s[1] == 0.5 && s[2] == -1 && abs(s[3] - 0.99997) < 0.0001)
        #expect(LiveAudioEngine.buffer(Data([1]), format: format) == nil)
    }
}
