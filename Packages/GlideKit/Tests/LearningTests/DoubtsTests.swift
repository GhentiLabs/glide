import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct DoubtsTests {
    /// Stands in for the spell checker: only these count as misspelled.
    private let isMisspelled: (String) -> Bool = { ["tomor", "pytorch", "PyTorch", "Kubernetes"].contains($0) }

    private func fix(_ raw: String, final: String) -> DictationRecord {
        var r = DictationRecord(app: nil, rawTranscript: raw, refinedText: raw, finalText: final)
        r.diff = Labeller.label(raw: raw, pasted: raw, final: final)
        r.verdict = .edited
        return r
    }

    @Test func aWordCutOffMidTypingIsFlagged() {
        let record = fix("send it to the team uh tomorrow", final: "Send it to the team tomor")
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == .misspelled("tomor"))
    }

    @Test func aNameFromAMisheardFixIsNotATypo() {
        let record = fix("deploy it to cooper netties today", final: "Deploy it to Kubernetes today.")
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == nil)
    }

    @Test func reformattingAWordTheSpeakerSaidIsNotATypo() {
        let record = fix("we moved to pytorch last week", final: "We moved to PyTorch last week.")
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == nil)
    }

    @Test func aFixThatChangesMostOfTheDictationIsFlagged() {
        let record = fix("um send the report to dana today", final: "Send the report to Dana. Also attached are the Q3 budget, the slides and my notes from the offsite.")
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == .mostlyChanged)
        // A pure rewrite never trains, so it isn't worth asking about.
        #expect(Labeller.doubt(fix("so um can you send me the report", final: "Hi Dana, attached is the Q3 budget, thanks."), isMisspelled: isMisspelled) == nil)
    }

    @Test func aWordTheRecordingDoesNotBearOutIsAskedAbout() {
        var record = fix("deploy it to cooper netties today", final: "Deploy it to Kubernetes today.")
        record.diff[1].unclear = true
        #expect(record.diff[1].after == "Kubernetes")
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == .unclear("Kubernetes"))
        record.finalSource = .history  // editing the text in Glide doesn't answer the question
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == .unclear("Kubernetes"))
        record.confirmed = true
        #expect(Labeller.doubt(record, isMisspelled: isMisspelled) == nil)
        // An everyday word teaches nothing, so it isn't worth asking about.
        var everyday = fix("the whether is nice", final: "The weather is nice.")
        everyday.diff = everyday.diff.map { var span = $0; span.unclear = span.kind == .misheard ? true : nil; return span }
        #expect(everyday.diff.contains { $0.unclear == true })
        #expect(Labeller.doubt(everyday, isMisspelled: isMisspelled) == nil)
    }

    @Test func confirmedEditedInGlideOrExcludedFixesAreTrusted() {
        var confirmed = fix("send it to the team uh tomorrow", final: "Send it to the team tomor")
        confirmed.confirmed = true
        var edited = confirmed
        (edited.confirmed, edited.finalSource) = (nil, .history)
        var excluded = confirmed
        (excluded.confirmed, excluded.excluded) = (nil, true)
        #expect([confirmed, edited, excluded].allSatisfy { Labeller.doubt($0, isMisspelled: isMisspelled) == nil })
    }

    @Test func doubtedFixesWaitOutOfTraining() {
        // Varied sentences, so one of them is held out.
        let good = ["now", "again", "today", "at last", "for once", "this week", "after all"]
            .map { fix("so um the build is green \($0)", final: "So the build is green \($0).") }
        var hard = fix("so um the build is green now", final: "So the build is green now.")
        hard.hardToLearn = true
        let typo = fix("send it to the team uh tomorrow", final: "Send it to the team tomor")
        let pairs = Labeller.cleanupPairs(from: good + [hard, typo], isMisspelled: isMisspelled)
        #expect(pairs.count == good.count)
        #expect(!pairs.contains { $0.id == hard.id || $0.id == typo.id })
    }
}
