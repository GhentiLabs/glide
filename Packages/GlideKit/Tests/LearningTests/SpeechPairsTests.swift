import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct TrainingScheduleTests {
    @Test func manualTrainingNeverAsksAnInactiveSchedulerToDefer() {
        func inactiveScheduler() -> Bool {
            Issue.record("An unscheduled shouldDefer call crashes Train Now")
            return true
        }
        #expect(TrainingPlan.stopReason(automatic: false, externalPower: { true }, shouldDefer: inactiveScheduler) == nil)
        #expect(TrainingPlan.stopReason(automatic: false, externalPower: { false }, shouldDefer: inactiveScheduler) == nil)
        #expect(TrainingPlan.stopReason(automatic: true, externalPower: { true }, shouldDefer: { true }) == .macNeeded)
        #expect(TrainingPlan.stopReason(automatic: true, externalPower: { false }, shouldDefer: { false }) == .unplugged)
        #expect(TrainingPlan.stopReason(automatic: true, externalPower: { true }, shouldDefer: { false }) == nil)
    }
}

@Suite struct SpeechPairsTests {
    @Test func automaticTrainingWaitsForNewDataAndCooldown() {
        #expect(!TrainingPlan.ready([], previous: [], last: nil, minimumNew: 1, automatic: false))
        #expect(TrainingPlan.ready(["a"], previous: ["a"], last: .now, minimumNew: 1, automatic: false))
        #expect(!TrainingPlan.ready(["a"], previous: ["a"], last: nil, minimumNew: 1, automatic: true))
        #expect(!TrainingPlan.ready(["a"], previous: [], last: .now, minimumNew: 1, automatic: true))
        #expect(TrainingPlan.ready(["a"], previous: [], last: .distantPast, minimumNew: 1, automatic: true))
    }

    private func example(_ n: Int) -> DictationRecord {
        var record = DictationRecord(app: nil, rawTranscript: "um install pie torch on machine \(n)",
            refinedText: "Install pie torch on machine \(n).", finalText: "Install PyTorch on machine \(n) tomorrow!",
            diff: [EditSpan(pastedWords: 1..<3, finalWords: 1..<2, before: "pie torch", after: "PyTorch", kind: .misheard).agreed,
                   EditSpan(pastedWords: 5..<5, finalWords: 5..<6, before: "", after: "tomorrow!", kind: .addition)],
            verdict: .edited)
        record.confirmed = true
        return record
    }

    private func pairs(_ records: [DictationRecord], _ dictionary: [DictionaryEntry], missing: UUID? = nil) -> [SpeechPair] {
        Labeller.speechPairs(from: records, dictionary: dictionary, hasAudio: { $0 != missing }, isCommonWord: { _ in true })
    }

    @Test func onlyMishearingsChangeVerbatimSpeech() {
        let records = (1...40).map(example)
        let word = DictionaryEntry(word: "PyTorch")
        let saved = pairs(records, [word])
        #expect(saved.count == records.count)
        #expect(saved.first?.target == "um install PyTorch on machine 1")
        #expect(saved.first?.fixes.first?.heard == ["pie", "torch"])
        #expect(saved.first?.fixes.first?.reviewed == true)
        #expect(saved.first?.fixes.first?.range == 2..<3)
        #expect(saved.contains { $0.heldOut })
        #expect(saved.contains { !$0.heldOut })
        #expect(pairs(records, []).isEmpty)
        var paused = word
        paused.revertedIn = [UUID(), UUID()]
        #expect(pairs(records, [paused]).isEmpty)
    }

    @Test func uncertainExcludedAndMissingAudioNeverTeachAndRepeatsStayTogether() {
        var records = (1...40).map(example)
        records[0].diff[0].unclear = true
        records[1].excluded = true
        records[2].skipReason = .passwordField
        records[3].diff[0] = records[3].diff[0].decided(.mine)
        records[4].diff[0].pastedWords = 0..<99
        records[5].verdict = .pending
        records.append(DictationRecord(app: nil, rawTranscript: records[7].rawTranscript, refinedText: "kept", verdict: .untouched))
        let data = pairs(records, [DictionaryEntry(word: "PyTorch")], missing: records[6].id)
        #expect(Set(data.map(\.id)).isDisjoint(with: records.prefix(7).map(\.id)))
        #expect(!data.contains { $0.id == records.last?.id })
    }

    @Test func unreviewedEditsNeedIndependentTrainingEvidence() {
        let dictionary = [DictionaryEntry(word: "PyTorch"), DictionaryEntry(word: "ExampleKit")]
        let records = (1...40).map(example)
        var edit = (51...150).map(example).first { !Labeller.isHeldOut($0.rawTranscript) }!
        edit.confirmed = nil
        edit.diff[0].chosen = nil
        edit.diff[0].after = "ExampleKit"
        edit.labellerVersion = Labeller.version
        var other = edit
        other.id = UUID()
        other.rawTranscript = (51...150).map { "um install pie torch on machine \($0)" }.first(where: Labeller.isHeldOut)!
        let data = pairs(records + [edit, other], dictionary)
        #expect(!data.contains { $0.id == edit.id })
        other.rawTranscript = (151...250).map { "um install pie torch on machine \($0)" }.first { !Labeller.isHeldOut($0) }!
        #expect(pairs(records + [edit, other], dictionary).contains { $0.id == edit.id })
        edit.diff[0] = edit.diff[0].decided(.misheard)
        #expect(pairs(records + [edit], dictionary).contains { $0.id == edit.id })
    }

    @Test func anOlderOrdinaryUseOfANameStillChecksTheProfile() throws {
        let fix = EditSpan(pastedWords: 1..<2, finalWords: 1..<2, before: "turn", after: "Tern", kind: .misheard).agreed
        let name = DictationRecord(app: nil, rawTranscript: "the turn app", refinedText: "The turn app",
                                   finalText: "The Tern app", diff: [fix], verdict: .edited)
        let control = DictationRecord(time: .distantPast, app: nil, rawTranscript: "please turn left", refinedText: "Please turn left.", verdict: .untouched)
        let recent = (0..<6).map { DictationRecord(app: nil, rawTranscript: "other \($0)", refinedText: "Other", verdict: .untouched) }
        let list = pairs([control, name] + recent, [DictionaryEntry(word: "Tern")])
        let term = try #require(list.first { $0.id == name.id })
        #expect(term.fixes.first?.context == .init(before: nil, after: "app"))
        #expect(list.contains { $0.id == control.id && $0.heldOut })
    }

    @Test func controlsCanOnlyJudgeAndAreRequiredForTraining() {
        let records = (1...40).map(example)
        let word = DictionaryEntry(word: "PyTorch")
        let control = DictationRecord(app: nil, rawTranscript: "just leave this alone", refinedText: "Just leave this alone.", verdict: .untouched)
        #expect(!TrainingPlan(speech: pairs(records, [word])).eligible)
        let plan = TrainingPlan(speech: pairs([control] + records, [word]))
        #expect(plan.eligible)
        #expect(plan.controls == 1)
        #expect(plan.speech.last?.target == control.rawTranscript)
        #expect(plan.speech.last?.heldOut == true)
        #expect(plan.speech.last?.corrected == false)
    }
}
