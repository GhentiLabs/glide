import Foundation
import GlideCore
import Testing
@testable import Recognizer

@Suite struct SpeechProfileTests {
    private let id = UUID()
    private let close = SpeechProfile.Observation(range: 1..<3, heard: ["pie", "torch"], vector: [1, 0.2])

    @Test func requiresAcousticEvidenceAndPreservesPunctuation() throws {
        var profile = SpeechProfile()
        profile.examples = [.init(id: id, heard: close.heard, word: "PyTorch", vector: [1, 0], radius: 0.35)]
        let text = "Install “pie torch,” please."
        let reloaded = try JSONDecoder().decode(SpeechProfile.self, from: JSONEncoder().encode(profile))
        #expect(reloaded.applying(to: text, observations: [close]) == "Install “PyTorch,” please.")
        let far = SpeechProfile.Observation(range: close.range, heard: close.heard, vector: [0, 1])
        #expect(profile.applying(to: text, observations: [far]) == text)
        profile.protect([close])
        #expect(profile.applying(to: text, observations: [close]) == text)
        profile.forget(["pytorch"])
        #expect(profile.count == 0)
    }

    @Test func conflictingLabelsAbstainAndReclassificationTakesBackAWord() {
        var profile = SpeechProfile()
        profile.examples = ["PyTorch", "PieTorch"].map { .init(id: id, heard: close.heard, word: $0, vector: [1, 0], radius: 0.35) }
        let text = "Install pie torch."
        #expect(profile.applying(to: text, observations: [close]) == text)
        profile.remove(records: [id])
        #expect(profile.count == 0)
    }

    @Test func onlyTheMajoritySpeakerUsesPersonalRecognition() throws {
        let main: [Float] = [1, 0], guest: [Float] = [0, 1]
        #expect(SpeechProfile.mainVoice([main, guest]) == nil)
        var profile = SpeechProfile()
        profile.speaker = try #require(SpeechProfile.mainVoice([main, guest, [1, 0.1]]))
        #expect(profile.recognizes(main))
        #expect(!profile.recognizes(guest))
        #expect(!profile.recognizes([]))
    }

    @Test func speakerRateNeedsRepeatedWinsAboveAnyRegression() {
        var samples: [SpeechProfile.Trial] = [
            .init(rate: 1.04, margin: 0.01, saved: 2, corrected: true),
            .init(rate: 1.04, margin: 0.02, saved: 1, corrected: true),
            .init(rate: 1.04, margin: 0.015, saved: -1, corrected: false),
            .init(rate: 0.96, margin: 0.01, saved: 1, corrected: true),
            .init(rate: 0.96, margin: 0.02, saved: 1, corrected: false)
        ]
        #expect(SpeechProfile.bestRetry(samples) == nil)
        samples.append(.init(rate: 0.96, margin: 0.03, saved: 1, corrected: true))
        let chosen = SpeechProfile.bestRetry(samples)
        #expect(chosen?.rate == 0.96)
        #expect(chosen?.margin == 0.01)
    }

    @Test func gainsCannotPayForRegressions() {
        var score = Validation()
        score.score(corrected: true, before: 4, after: 4)
        score.score(corrected: false, before: 3, after: 0)
        #expect(!score.improved)
        score.score(corrected: true, before: 2, after: 0)
        #expect(score.improved)
        score.score(corrected: false, before: 0, after: 1)
        #expect(!score.improved)
        #expect(score.before == 6 && score.after == 4 && score.regressions == 1)
    }
}
