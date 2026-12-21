import AVFoundation
import Testing
@testable import AudioCapture

@Suite struct MeetingAudioTests {
    /// Ten seconds of 440 Hz in stereo at 44.1 kHz, as AAC in an MPEG-4 file: what a video's sound is.
    private func movie(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("clip.mp4")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 10)!
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<2 {
            for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![channel][i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 44_100) }
        }
        try file.write(from: buffer)
        file.close()
        return url
    }

    private func samples(_ url: URL) throws -> (rate: Double, channels: UInt32, values: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return (file.fileFormat.sampleRate, file.fileFormat.channelCount, Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))))
    }

    @Test func aMoviesSoundBecomesTheFileARecordingIsAndCompressesForKeeping() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appendingPathComponent("audio.caf")
        try await MeetingAudio.convert(try movie(in: folder), to: audio)

        let converted = try samples(audio)
        #expect(converted.rate == 16_000)
        #expect(converted.channels == 1)
        #expect(abs(converted.values.count - 160_000) < 1_600, "got \(converted.values.count)")
        #expect((converted.values[16_000..<32_000].map(abs).max() ?? 0) > 0.3)

        let kept = try MeetingAudio.compress(audio)
        #expect(kept.lastPathComponent == "audio.m4a")
        let compressed = try samples(kept)
        #expect(abs(compressed.values.count - converted.values.count) < 1_600, "got \(compressed.values.count)")
        #expect((compressed.values[16_000..<32_000].map(abs).max() ?? 0) > 0.3)
        let size = { (url: URL) in try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0 }
        #expect(try size(kept) < size(audio) / 3)
    }

    @Test func aFileWithNoSoundIsRefused() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = folder.appendingPathComponent("notes.mp4")
        try Data("not a movie".utf8).write(to: text)
        await #expect(throws: (any Error).self) { try await MeetingAudio.convert(text, to: folder.appendingPathComponent("audio.caf")) }
    }
}
