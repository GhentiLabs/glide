import AVFoundation
import Testing
@testable import AudioCapture

@Suite struct MeetingTrackTests {
    @Test func pauseIsExcludedFromAudioAndClock() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        let track = try Track(url: url, origin: now.addingTimeInterval(-30))
        track.skip(30)
        #expect(track.elapsed(at: now) == 0)
        track.append(tone(sampleRate: 48_000))
        #expect(track.level > 0.5)
        track.close()
        #expect(abs(try samples(url).count - 8_000) < 100)
    }

    /// AirPods connecting two seconds into a call leave a gap and drop the rate; what follows must still land at its own time.
    @Test func aDeviceSwitchKeepsTheTrackOnTheClock() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try Track(url: url, origin: Date(timeIntervalSinceNow: -2))
        track.append(tone(sampleRate: 48_000))
        var taken = track.take()
        track.append(tone(sampleRate: 24_000))
        taken += track.take()
        track.close()

        let samples = try samples(url)
        // The live transcript reads the same sound on the same clock.
        #expect(taken.count == samples.count && track.take().isEmpty)
        // The first half second ends at 2 s; the second follows it.
        #expect(abs(samples.count - 40_000) < 1_600, "got \(samples.count)")
        #expect((samples[..<22_000].map(abs).max() ?? 1) == 0)
        #expect((samples[26_000..<30_000].map(abs).max() ?? 0) > 0.4)
        #expect((samples[34_000..<38_000].map(abs).max() ?? 0) > 0.4)
    }

    /// AVAudioConverter mixes more than two channels down to silence.
    @Test(arguments: [1, 2, 9]) func everyChannelCountIsHeard(channels: Int) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try Track(url: url, origin: .now)
        track.append(tone(sampleRate: 48_000, channels: channels))
        track.close()
        #expect((try samples(url).map(abs).max() ?? 0) > 0.4)
    }

    private func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// Half a second at 440 Hz, the same in every channel.
    private func tone(sampleRate: Double, channels: Int = 1) -> AVAudioPCMBuffer {
        // Up to stereo, a plain format as the call tap's is; more channels need a layout, as the microphone's has.
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
        let format = channels <= 2
            ? AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels))!
            : AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: layout)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate / 2))!
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<channels {
            for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![channel][i] = Float(0.5 * sin(2 * .pi * 440 * Double(i) / sampleRate)) }
        }
        return buffer
    }
}
