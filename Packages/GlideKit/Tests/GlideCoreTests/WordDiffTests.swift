import Foundation
import Testing
@testable import GlideCore

@Suite struct WordDiffTests {
    @Test func distances() {
        #expect(wordEditDistance([], []) == 0)
        #expect(wordEditDistance([], ["a", "b"]) == 2)
        #expect(wordEditDistance(["a", "b"], []) == 2)
        #expect(wordEditDistance(["the", "cat", "sat"], ["the", "bat", "sat", "down"]) == 2)
    }

    @Test func normalizing() {
        #expect(normalizedWords("Hello, World! It's fine.") == ["hello", "world", "it's", "fine"])
    }

    @Test func speechScoresOnlyCorrectedWordsAndProtectsTheRest() throws {
        let fix = SpeechPair.Fix(heard: ["pie", "torch"], word: "PyTorch", reviewed: true, range: 2..<3)
        let clip = SpeechPair(id: UUID(), target: "never uninstall PyTorch today", fixes: [fix], heldOut: true)
        let control = SpeechPair(id: UUID(), target: "send it", fixes: [], heldOut: false)
        var score = Validation(trainingIDs: [UUID()])
        score.score(clip, before: "never uninstall pie torch today", after: "never uninstall PyTorch today")
        #expect(!score.improved)
        score.score(control, before: "send it", after: "Send it!")
        #expect(score.before == 1 && score.after == 0 && score.improved)
        #expect(score.speech?.formatting == 1)
        score.score(clip, before: "never uninstall pie torch today", after: "uninstall PyTorch today")
        #expect(!score.improved)
        #expect(score.speech?.regressed == [clip.id])
        let saved = try JSONEncoder().encode(TrainingReport(trained: 1, validation: score))
        #expect(!String(decoding: saved, as: UTF8.self).contains("PyTorch"))
        let report = try JSONDecoder().decode(TrainingReport.self, from: saved)
        #expect(report.validation?.speech?.regressed == [clip.id])
        #expect(!report.kept)
    }

    @Test func unrelatedImprovementsCannotEarnAProfile() {
        let clip = SpeechPair(id: UUID(), target: "I need PyTorch",
            fixes: [.init(heard: ["pie", "torch"], word: "PyTorch", reviewed: true, range: 2..<3)], heldOut: true)
        var score = Validation(trainingIDs: [])
        score.score(clip, before: "we want pie torch", after: "I need pie torch")
        #expect(score.before == score.after && !score.improved)
        let control = SpeechPair(id: UUID(), target: "do not cancel", fixes: [], heldOut: false)
        score.score(control, before: "do not cancel", after: "do cancel")
        #expect(score.regressions == 1 && score.speech?.regressed == [control.id])
    }
}
