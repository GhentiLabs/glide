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

    @Test func retryPositionsDoNotDriftOnLongRecordings() throws {
        let samples = (0..<960_000).map(Float.init)
        for rate in SpeechProfile.rates {
            let result = SpeechProfile.resample(samples, rate: rate)
            let last = try #require(result.last)
            #expect(abs(last - Float(Double(result.count - 1) * Double(rate))) < 0.1)
            #expect(last < Float(samples.count - 1))
        }
        #expect(SpeechProfile.resample([], rate: 0.96).isEmpty)
        #expect(SpeechProfile.resample([1], rate: 1.04) == [1])
    }

    @Test func speakerRateNeedsRepeatedWinsAboveAnyRegression() {
        var samples: [SpeechProfile.Trial] = [
            .init(rate: 1.04, margin: 0.01, saved: 2),
            .init(rate: 1.04, margin: 0.02, saved: 1),
            .init(rate: 1.04, margin: 0.015, saved: -1),
            .init(rate: 0.96, margin: 0.01, saved: 1)
        ]
        #expect(SpeechProfile.bestRetry(samples) == nil)
        samples.append(.init(rate: 0.96, margin: 0.03, saved: 1))
        let chosen = SpeechProfile.bestRetry(samples)
        #expect(chosen?.rate == 0.96)
        #expect(chosen?.margin == 0.01)
    }

    @Test func repeatedSpansTeachOnlyWhenUnambiguous() {
        let fix = SpeechPair.Fix(heard: close.heard, word: "PyTorch", reviewed: true, range: 1..<2)
        let pair = SpeechPair(id: id, target: "Use PyTorch", fixes: [fix], heldOut: false)
        var profile = SpeechProfile()
        profile.learn(pair, from: [close, close])
        #expect(profile.count == 0)
        profile.learn(SpeechPair(id: id, target: pair.target, fixes: [fix], heldOut: true), from: [close])
        #expect(profile.count == 0)
        profile.learn(SpeechPair(id: id, target: "pie torch", fixes: [], heldOut: false), from: [close])
        #expect(profile.count == 0)
        profile.learn(pair, from: [close])
        #expect(profile.count == 1)
    }

    @Test func commonWordNeedsContextEvenWhenTheAudioMatches() {
        let fix = SpeechPair.Fix(heard: ["turn"], word: "Tern", reviewed: true, range: 1..<2,
                                 context: .init(before: nil, after: "model"))
        let pair = SpeechPair(id: id, target: "the Tern model", fixes: [fix], heldOut: false)
        let observation = SpeechProfile.Observation(range: 1..<2, heard: ["turn"], vector: [1, 0])
        var profile = SpeechProfile()
        profile.learn(pair, from: [observation])
        #expect(profile.applying(to: "the turn model.", observations: [observation]) == "the Tern model.")
        #expect(profile.applying(to: "please turn left.", observations: [observation]) == "please turn left.")
        #expect(profile.applying(to: "your turn", observations: [observation]) == "your turn")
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
