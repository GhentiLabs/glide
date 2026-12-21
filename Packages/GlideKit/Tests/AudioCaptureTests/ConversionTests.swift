import AVFoundation
import Testing
@testable import AudioCapture

@Suite struct ConversionTests {
    /// About one second of a 440 Hz tone in 1024-frame buffers, as the tap delivers it.
    private func feed(_ recorder: AudioRecorder, sampleRate: Double) {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        var phase = 0.0
        for _ in 0..<Int((sampleRate / 1024).rounded()) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            buffer.frameLength = 1024
            for i in 0..<1024 {
                buffer.floatChannelData![0][i] = Float(0.5 * sin(phase))
                phase += 2 * .pi * 440 / sampleRate
            }
            recorder.consume(buffer)
        }
    }

    private func zeroCrossings(_ samples: ArraySlice<Float>) -> Int {
        zip(samples, samples.dropFirst()).count { ($0 < 0) != ($1 < 0) }
    }

    /// One second of 48 kHz audio in 1024-frame buffers should come out as about 16 000 samples with the signal intact.
    @Test func resamples48kTo16k() {
        let recorder = AudioRecorder()
        feed(recorder, sampleRate: 48_000)
        let samples = recorder.stop()
        #expect(abs(samples.count - 16_043) < 400, "got \(samples.count)")
        #expect((samples.map(abs).max() ?? 0) > 0.4)
    }

    /// AirPods connecting drop the input from 48 kHz to 24 kHz; the audio after that must keep its length and pitch.
    @Test func followsASampleRateChange() {
        let recorder = AudioRecorder()
        feed(recorder, sampleRate: 48_000)
        feed(recorder, sampleRate: 24_000)
        let samples = recorder.stop()
        #expect(abs(samples.count - 31_744) < 800, "got \(samples.count)")
        // 440 Hz crosses zero 440 times in half a second.
        #expect(abs(zeroCrossings(samples.suffix(8_000)) - 440) < 5)
    }
}
