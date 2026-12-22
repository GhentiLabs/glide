import AVFoundation
import Foundation
import GlideCore
import Testing
@testable import Recognizer

@Suite struct LiveWordsTests {
    typealias W = Meeting.Word

    /// Sound that says when it was recorded, so a stand-in recognizer can tell which of `script` it holds.
    private func sound(_ seconds: Range<Int>) -> [Float] { (seconds.lowerBound * 16_000..<seconds.upperBound * 16_000).map { Float($0) / 16_000 } }

    /// What `script` leaves at each step when it arrives two seconds at a time.
    private func hear(_ script: [W], until end: Int) async -> (live: LiveWords, longest: Double) {
        var live = LiveWords(), longest = 0.0
        for start in stride(from: 0, to: end, by: 2) {
            await live.hear(sound(start..<start + 2)) { audio in
                let from = Double(audio[0]), to = Double(audio.last!)
                return script.filter { $0.start >= from - 0.01 && $0.end <= to }.map { W($0.text, $0.start - from, $0.end - from) }
            }
            longest = max(longest, Double(live.audio.count) / 16_000)
        }
        return (live, longest)
    }

    private func same(_ a: [W], _ b: [W]) -> Bool {
        a.map(\.text) == b.map(\.text) && zip(a, b).allSatisfy { abs($0.start - $1.start) < 0.01 }
    }

    @Test func aPauseSettlesWhatCameBefore() async {
        let script = [W("Hello", 0.2, 0.6), W("there.", 0.7, 1.1), W("Shall", 4.5, 4.8), W("we", 4.9, 5.0), W("start?", 5.1, 5.6)]
        let (live, longest) = await hear(script, until: 8)
        #expect(same(live.words, script))
        #expect(longest < 4)  // nothing before a pause is read again
    }

    /// Someone who never stops: every word still comes out once, at its time, without reading ever more sound.
    @Test func longSpeechWithoutAPauseLosesNothing() async {
        let script = (0..<180).map { W("w\($0)", Double($0) / 3 + 0.02, Double($0) / 3 + 0.3) }
        let (live, longest) = await hear(script, until: 60)
        #expect(same(live.words, script))
        #expect(longest <= LiveWords.longest + 2)
    }

    @Test func silenceIsForgotten() async {
        let (live, longest) = await hear([], until: 20)
        #expect(live.words.isEmpty && longest <= 1.01)
    }
}

/// The real model on a made-up call, arriving as it would live.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: SpeechRecognizer.modelDirectory.path)))
struct LiveTranscriptTests {
    @Test func readsAsWellAsTheFinishedRecording() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try MeetingTranscriptTests.speak(MeetingTranscriptTests.panel, into: folder)
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let audio = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let recognizer = SpeechRecognizer()
        try await recognizer.prepare { _ in }

        var live = LiveWords(), slowest = Duration.zero
        for start in stride(from: 0, to: audio.count, by: 32_000) {
            let began = ContinuousClock.now
            try await live.hear(Array(audio[start..<min(start + 32_000, audio.count)])) { try await recognizer.words(in: $0) }
            slowest = max(slowest, .now - began)
        }
        let plain = { (words: [Meeting.Word]) in words.map { $0.text.lowercased().filter(\.isLetter) } }
        let whole = plain(try await recognizer.words(in: url)), heard = plain(live.words)
        let changed = heard.difference(from: whole).count
        print("live: \(heard.count) words, \(changed) changes from the finished recording, slowest step \(slowest)")
        #expect(changed <= whole.count / 10)
        #expect(slowest < .seconds(1))
    }
}
