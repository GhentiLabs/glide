import AVFoundation
import Testing
@testable import AudioCapture

@Suite struct CuesTests {
    /// A real engine that renders by hand, so it plays without a speaker.
    private let engine: AVAudioEngine
    private let cues: Cues
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    init() throws {
        engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        cues = Cues(engine: engine, finished: .dataRendered)
    }

    /// The loudest sample of the next moment, or until the speaker closes.
    private func listen(seconds: Double) -> Float {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        var peak: Float = 0
        for _ in 0..<Int((seconds * 44_100 / 4096).rounded(.up)) {
            guard (try? engine.renderOffline(4096, to: buffer)) == .success else { break }
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(buffer.floatChannelData![0][i])) }
        }
        return peak
    }

    /// Rendering by hand can outrun AVAudioPlayerNode, which switches cues on its own queue.
    private func hears(louderThan level: Float, within seconds: Double) -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while .now < deadline { if listen(seconds: 0.09) > level { return true } }
        return false
    }

    private func closes(within seconds: Double) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while cues.isRunning, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return !cues.isRunning
    }

    /// An open speaker kept the Mac from ever going to sleep on its own.
    @Test func closesTheSpeakerAfterEachCue() async throws {
        for _ in 0..<2 {
            cues.play(.start)
            #expect(cues.isRunning)
            #expect(listen(seconds: 0.4) > 0.05)
            #expect(try await closes(within: 5))
        }
    }

    @Test func aCueCutOffByTheNextLeavesTheSpeakerOpen() async throws {
        cues.play(.start)
        #expect(cues.isRunning)
        #expect(listen(seconds: 0.09) > 0.05)
        cues.play(.cancel)
        #expect(cues.isRunning)
        #expect(hears(louderThan: 0.06, within: 5))  // the first one's remainder peaks at 0.049
        #expect(try await !closes(within: 0.3))
        #expect(listen(seconds: 0.4) > 0.01)  // its fading end
        #expect(try await closes(within: 5))
    }
}
