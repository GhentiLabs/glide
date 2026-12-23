import AVFoundation
import Testing
@testable import AudioCapture

@Suite struct EchoRemoverTests {
    private static let seconds = 16, count = seconds * 16_000

    /// The user talks for the first three seconds of every eight, the call for the last six, so there's a second of both.
    @Test func theCallGoesAndTheUserStays() {
        let user = speech(1) { $0 % 8 < 3 }, call = speech(2) { $0 % 8 >= 2 }
        let echo = room(call, late: 1_100)
        let mic = zip(user, echo).map { $0 + $1 }
        var remover = EchoRemover(), cleaned: [Float] = []
        for start in stride(from: 0, to: Self.count, by: 32_000) {
            let part = start..<min(start + 32_000, Self.count)
            cleaned += remover.clean(mic: Array(mic[part]), call: Array(call[part]), last: part.upperBound == Self.count)
        }
        #expect(remover.delay != nil && cleaned.count == mic.count)
        // The second time round, once it has heard the room.
        #expect(power(cleaned, 12..<16) < power(mic, 12..<16) / 30)
        let both = 10..<11, off = zip(cleaned, user).map { $0 - $1 }
        #expect(power(off, both) < power(echo, both) / 5)
        #expect(power(off, 8..<10) < power(user, 8..<10) / 100)
    }

    /// Someone else's speakers can send the user's voice back in the call. It follows the user, so it isn't echo in this room.
    @Test func headphonesChangeNothing() {
        let user = speech(1) { $0 % 4 < 3 }, back = room(user, late: 5_600)
        let call = zip(speech(2) { $0 % 4 == 3 }, back).map { $0 + $1 }
        var remover = EchoRemover()
        let cleaned = remover.clean(mic: user, call: call, last: true)
        #expect(remover.delay == nil)
        #expect(power(zip(cleaned, user).map { $0 - $1 }, 0..<Self.seconds) < power(user, 0..<Self.seconds) / 1_000)
    }

    /// A call that plays nothing sends nothing, and its track makes up the silence later. The user's words can't wait for that.
    @Test func theUserIsHeardWhileTheCallIsQuiet() {
        let user = speech(1) { $0 < 6 }, call = speech(2) { $0 >= 8 }, echo = room(call, late: 1_100)
        let mic = zip(user, echo).map { $0 + $1 }
        var remover = EchoRemover()
        var cleaned = remover.clean(mic: Array(mic[..<96_000]), call: [])
        #expect(cleaned.count > 90_000)
        cleaned += remover.clean(mic: Array(mic[96_000...]), call: call, last: true)
        #expect(cleaned.count == mic.count)
        #expect(power(cleaned, 13..<16) < power(mic, 13..<16) / 30)
    }

    @Test func aKeptRecordingIsReplacedOnlyWhenItHasEcho() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let user = speech(1) { $0 % 8 < 3 }, call = speech(2) { $0 % 8 >= 2 }
        let clean = try write(user, folder.appendingPathComponent("alone.caf")), other = try write(call, folder.appendingPathComponent("call.caf"))
        #expect(try MeetingAudio.removeEcho(from: clean, of: other) == clean)

        let echo = room(call, late: 1_100)
        let mic = try write(zip(user, echo).map { $0 + $1 }, folder.appendingPathComponent("mic.caf"))
        let kept = try MeetingAudio.compress(mic)
        try FileManager.default.removeItem(at: mic)
        let result = try MeetingAudio.removeEcho(from: kept, of: MeetingAudio.compress(other))
        #expect(result.path == mic.path && FileManager.default.fileExists(atPath: kept.path))
        let file = try AVAudioFile(forReading: result)
        #expect(abs(Int(file.length) - Self.count) < 4_096)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        // The call's first words too, though they come before it could be recognized.
        #expect(power(samples, 3..<8) < power(echo, 3..<8) / 10 && power(samples, 12..<15) < power(echo, 12..<15) / 10)
    }

    /// Noise in syllables of uneven length and pitch, during the seconds `talks` allows.
    private func speech(_ seed: UInt64, talks: (Int) -> Bool) -> [Float] {
        var random = Seeded(state: seed &* 0x9E37_79B9_7F4A_7C15), samples: [Float] = []
        while samples.count < Self.count {
            let length = Int.random(in: 1_600...4_800, using: &random), loud = Float.random(in: 0.05...0.4, using: &random), dull = Float.random(in: 0.2...0.95, using: &random)
            var last: Float = 0
            for i in 0..<length {
                last = dull * last + (1 - dull) * Float.random(in: -1...1, using: &random)
                samples.append(talks(samples.count / 16_000) ? last * loud * sin(.pi * Float(i) / Float(length)) : 0)
            }
        }
        return Array(samples[..<Self.count])
    }

    /// What a microphone hears of `sound` from a speaker: a little late, with reflections off the desk and the walls.
    private func room(_ sound: [Float], late: Int) -> [Float] {
        let paths: [(Int, Float)] = [(0, 0.5), (37, -0.25), (210, 0.2), (690, -0.12), (1_400, 0.06)]
        return sound.indices.map { i in paths.reduce(0) { $0 + (i >= late + $1.0 ? sound[i - late - $1.0] * $1.1 : 0) } }
    }

    private func power(_ samples: [Float], _ seconds: Range<Int>) -> Float {
        samples[(seconds.lowerBound * 16_000)..<(seconds.upperBound * 16_000)].reduce(0) { $0 + $1 * $1 }
    }

    private func write(_ samples: [Float], _ url: URL) throws -> URL {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        try file.write(from: buffer)
        file.close()
        return url
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }
}
