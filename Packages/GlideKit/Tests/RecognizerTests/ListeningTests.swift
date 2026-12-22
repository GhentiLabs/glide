import FluidAudio
import Foundation
import Testing
@testable import Recognizer

/// A made-up model with one token per letter, "say"ing a sentence by making each letter likely for one frame.
@Suite struct ListeningTests {
    private let blank = ContextBiasingConstants.defaultBlankId

    private func encode(_ text: String) -> [Int] { text.utf8.map(Int.init) }

    private func speech(_ said: String, sureness: Float = 6) -> [[Float]] {
        said.utf8.flatMap { letter in
            [Int(letter), blank].map { loud in
                (0...blank).map { $0 == loud ? -0.1 : $0 == blank ? -2 : -sureness }
            }
        }
    }

    /// Checks `text` against speech of `said`, where the recognizer wrote `heard`. Every letter takes two frames.
    private func check(_ text: String, insteadOf range: Range<Int>, heard: String, said: String, confidence: Float = 1, sureness: Float = 6) -> String {
        let words = heard.split(separator: " ").map(String.init), seconds = Double(said.utf8.count * 2) * 0.08
        let timings = words.enumerated().map { i, word in
            WordTiming(word: word, startTime: seconds * Double(i) / Double(words.count), endTime: seconds * Double(i + 1) / Double(words.count))
        }
        let support = Listening.said(
            text.split(separator: " ").map(String.init), insteadOf: range, of: timings, confidence: words.map { _ in confidence },
            speech: speech(said, sureness: sureness), frame: 0.08, encode: encode)
        return "\(support)"
    }

    @Test func theWordThatWasSaidWins() {
        #expect(check("vicar", insteadOf: 1..<2, heard: "the pig said", said: "the vicar said") == "yes")
        #expect(check("large", insteadOf: 1..<2, heard: "the big dog", said: "the big dog") == "no")
        #expect(check("right away", insteadOf: 2..<2, heard: "call me", said: "call me") == "no")
        #expect(check("by", insteadOf: 2..<2, heard: "send it monday", said: "send it by monday") == "yes")
    }

    @Test func confidenceSettlesACloseCall() {
        // One letter apart and faintly said, so the audio alone can't tell.
        #expect(check("bit", insteadOf: 1..<2, heard: "the big dog", said: "the big dog", sureness: 6) == "unsure")
        #expect(check("bit", insteadOf: 1..<2, heard: "the big dog", said: "the big dog", confidence: 0.5, sureness: 6) == "yes")
    }

    @Test func digitsAndMissingAudioAreUnsure() {
        #expect(check("50", insteadOf: 1..<2, heard: "the big dog", said: "the big dog") == "unsure")
        let none = Listening.said(["a"], insteadOf: 0..<0, of: [], confidence: [], speech: [], frame: 0, encode: encode)
        #expect("\(none)" == "unsure")
    }

    @Test func likelihoodCountsEveryWayToSpaceTheLetters() {
        // Two frames, one letter: "a-", "-a" and "aa" all spell it.
        let p: Float = 0.5, frame = (0...blank).map { $0 == 97 || $0 == blank ? log(p) : -Float.infinity }
        #expect(abs(exp(Listening.likelihood(of: [97], in: [frame, frame])) - 0.75) < 0.001)
        // A doubled letter needs a gap, which two frames don't leave.
        #expect(Listening.likelihood(of: [97, 97], in: [frame, frame]) == -.infinity)
    }
}
