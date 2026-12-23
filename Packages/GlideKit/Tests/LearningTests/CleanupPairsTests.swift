import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct CleanupPairsTests {
    private func record(_ raw: String, pasted: String, final: String?, at minute: Int) -> DictationRecord {
        var r = DictationRecord(time: Date(timeIntervalSince1970: Double(minute) * 60), app: nil, rawTranscript: raw, refinedText: pasted)
        if let final {
            r.finalText = final
            r.diff = Labeller.label(raw: raw, pasted: pasted, final: final)
            r.verdict = .edited
        } else {
            r.verdict = .untouched
        }
        return r
    }

    /// The cleanup model dropped words the user said; putting them back is exactly what it should learn.
    private func restored(_ day: String, at minute: Int) -> DictationRecord {
        record("Could we move uh the standup to \(day)?", pasted: "The standup to \(day)?", final: "Could we move the standup to \(day)?", at: minute)
    }

    /// Made-up days, so the held-out split has different transcripts to work with.
    private static let days = (1...200).map { "day \($0)" }

    /// `count` corrections, the first `heldOut` of them held out and the rest trained on.
    private func corrections(_ count: Int = 32, heldOut: Int = 8) -> [DictationRecord] {
        let held = Self.days.filter { Labeller.isHeldOut("Could we move uh the standup to \($0)?") }
        let trained = Self.days.filter { !Labeller.isHeldOut("Could we move uh the standup to \($0)?") }
        return (held.prefix(heldOut) + trained.prefix(count - heldOut)).enumerated().map { restored($1, at: $0) }
    }

    @Test func trainNowAndAutomaticRunsRequireUntouchedControls() {
        let corrections = Labeller.cleanupPairs(from: corrections(), isMisspelled: { _ in false })
        #expect(TrainingPlan(speech: [], cleanup: corrections).cleanup.isEmpty)
        let untouched = CleanupPair(input: "Hello", target: "Hello.", heldOut: true, corrected: false)
        #expect(TrainingPlan(speech: [], cleanup: corrections + [untouched]).cleanup.count == 33)
        #expect(!TrainingPlan.ready([], previous: [], last: nil, minimumNew: 1, automatic: false))
        #expect(TrainingPlan.ready(["a"], previous: ["a"], last: .now, minimumNew: 1, automatic: false))
        #expect(!TrainingPlan.ready(["a"], previous: ["a"], last: nil, minimumNew: 1, automatic: true))
        #expect(!TrainingPlan.ready(["a"], previous: [], last: .now, minimumNew: 1, automatic: true))
        #expect(TrainingPlan.ready(["a"], previous: [], last: .distantPast, minimumNew: 1, automatic: true))
    }

    @Test func restoredWordsTeachTheCleanupModel() {
        #expect(restored("Thursday", at: 0).diff.map(\.kind) == [.restored, .formatting])
        let pairs = Labeller.cleanupPairs(from: corrections(), isMisspelled: { _ in false })
        #expect(pairs.count == 32)
        #expect(pairs[0].input == "Could we move uh the standup to \(pairs[0].input.dropFirst(32))")
        #expect(pairs.allSatisfy { $0.target == $0.input.replacingOccurrences(of: "uh ", with: "") })
        #expect(pairs.filter(\.heldOut).count == 8)
    }

    @Test func onlyANewOrRefixedCorrectionHasANewFingerprint() {
        let kept = record("Ship it on Friday.", pasted: "Ship it on Friday.", final: nil, at: 100)
        let before = Labeller.cleanupPairs(from: corrections() + [kept], isMisspelled: { _ in false })
        #expect(before.filter(\.corrected).count == 32)
        let first = before[0], learned = Labeller.fingerprint(first.id, target: first.target, model: "a")
        #expect(learned == Labeller.fingerprint(first.id, target: first.target, model: "a"))
        #expect(learned != Labeller.fingerprint(first.id, target: first.target + "!", model: "a"))
        #expect(learned != Labeller.fingerprint(kept.id, target: first.target, model: "a"))
        // A new base model starts with nothing learned, so every correction counts again.
        #expect(learned != Labeller.fingerprint(first.id, target: first.target, model: "b"))
    }

    @Test func tooFewCorrectionsTrainNothing() {
        #expect(Labeller.cleanupPairs(from: corrections(31), isMisspelled: { _ in false }).isEmpty)
    }

    @Test func nothingTrainsUntilEnoughCorrectionsAreHeldOut() {
        // With fewer, one word decides whether the run is kept.
        #expect(Labeller.cleanupPairs(from: corrections(60, heldOut: 7), isMisspelled: { _ in false }).isEmpty)
        #expect(Labeller.cleanupPairs(from: corrections(60, heldOut: 8), isMisspelled: { _ in false }).count == 60)
    }

    @Test func aDictationStaysOnItsSideAsHistoryGrows() {
        let first = Labeller.cleanupPairs(from: corrections(), isMisspelled: { _ in false })
        let later = Labeller.cleanupPairs(from: corrections(50, heldOut: 12), isMisspelled: { _ in false })
        for pair in first { #expect(later.first { $0.input == pair.input }?.heldOut == pair.heldOut) }
    }

    @Test func transcriptsTooLongToCleanAreLeftOut() {
        let long = restored("the day after the one after next", at: 100)
        let pairs = Labeller.cleanupPairs(from: corrections() + [long], isMisspelled: { _ in false }, fits: { !$0.contains("after next") })
        #expect(pairs.count == 32)
    }

    @Test func misheardRewrittenAndExcludedRecordsAreLeftOut() {
        let misheard = record("Deploy it to cooper netties today.", pasted: "Deploy it to cooper netties today.", final: "Deploy it to Kubernetes today.", at: 10)
        // Its one formatting change is the lowercase a paste mid-sentence makes, so it teaches nothing.
        let rewrite = record("Send the deck.", pasted: "Send the deck.", final: "Please send the slides to the whole team by noon.", at: 11)
        var excluded = restored("Friday", at: 12)
        excluded.excluded = true
        let pairs = Labeller.cleanupPairs(from: corrections() + [misheard, rewrite, excluded], isMisspelled: { _ in false })
        #expect(pairs.count == 32)
    }

    @Test func appStyleNeverBecomesTheGlobalPreference() {
        var other = restored("yesterday", at: 100)
        other.style = .formal
        let pairs = Labeller.cleanupPairs(from: corrections() + [other], isMisspelled: { _ in false })
        #expect(pairs.count == 32)
        #expect(!pairs.contains { $0.id == other.id })
    }

    @Test func aMixedFixTeachesOnlyItsCleanup() {
        // The filler and full stop are the cleanup model's job; the changed name isn't, so it goes back to what was pasted.
        let mixed = record("so um tell dana the build is green", pasted: "So um tell Dana the build is green",
                           final: "So tell Diana the build is green.", at: 50)
        #expect(mixed.diff.map(\.kind) == [.cleanup, .rewrite, .formatting])
        #expect(Labeller.teachableTarget(mixed) == "So tell Dana the build is green.")
        let pairs = Labeller.cleanupPairs(from: corrections() + [mixed], isMisspelled: { _ in false })
        #expect(pairs.last?.target == "So tell Dana the build is green.")
    }

    @Test func whatTheUserSaysTheySaidIsTheTranscript() {
        let said = "um ask the vicar about uh twenty two chairs"
        func checked(_ final: String) -> DictationRecord {
            var r = record("um ask the pig about uh twenty two chairs", pasted: "Ask the pig about uh 22 chairs.", final: final, at: 100)
            r.diff = r.diff.map { $0.after == "vicar" ? $0.decided(.misheard) : $0 }
            r.saidText = said
            return r
        }
        let pairs = Labeller.cleanupPairs(from: corrections() + [checked("Ask the vicar about 22 chairs.")], isMisspelled: { _ in false })
        #expect(Labeller.said(in: checked("Ask the vicar about 22 chairs.")) == said)
        #expect(pairs.count == 33)
        #expect(pairs.last?.input == said)
        #expect(pairs.last?.target == "Ask the vicar about 22 chairs.")
        // The wrong word is still in the text, or comes back when a rewrite is undone: either would teach "vicar" → "pig".
        for final in ["Ask the pig about 22 chairs.", "Ask our priest about 22 chairs."] {
            #expect(Labeller.cleanupPairs(from: corrections() + [checked(final)], isMisspelled: { _ in false }).count == 32)
        }
        // Unless the user says cleanup should have written it that way.
        var chosen = checked("Ask the vicar about 22 seats.")
        #expect(Labeller.cleanupPairs(from: corrections() + [chosen], isMisspelled: { _ in false }).last?.target == "Ask the vicar about 22 chairs.")
        for i in chosen.diff.indices where chosen.diff[i].after == "seats." { chosen.diff[i] = chosen.diff[i].decided(.cleanup) }
        #expect(Labeller.cleanupPairs(from: corrections() + [chosen], isMisspelled: { _ in false }).last?.target == "Ask the vicar about 22 seats.")
        // Only what the model is given has to fit.
        #expect(Labeller.cleanupPairs(from: corrections() + [checked("Ask the vicar about 22 chairs.")], isMisspelled: { _ in false },
                                      fits: { !$0.contains("vicar") }).count == 32)
    }

    @Test func revertedWordsKeepTheTextsLayout() {
        // Added and deleted words come back out without disturbing the line breaks around them.
        let added = record("Notes\nship it", pasted: "Notes\nship it", final: "Notes\nship it today please", at: 0)
        #expect(added.diff.map(\.kind) == [.addition])
        var both = added
        both.finalText = "Notes:\nship it today please"
        both.diff = Labeller.label(raw: both.rawTranscript, pasted: both.refinedText, final: both.finalText!)
        #expect(Labeller.teachableTarget(both) == "Notes:\nship it")
        let deleted = record("Notes\nship it now", pasted: "Notes\nship it now", final: "Notes:\nship", at: 0)
        #expect(Labeller.teachableTarget(deleted) == "Notes:\nship it now")
    }

    @Test func keptDictationsAreMixedInNewestFirstAndCapped() {
        let kept = (100..<200).map { record("Ship it on Friday \($0).", pasted: "ship it on Friday \($0).", final: nil, at: $0) }
        let pairs = Labeller.cleanupPairs(from: kept + corrections(), isMisspelled: { _ in false })
        #expect(pairs.count == 96)  // 32 corrections and 64 kept dictations
        #expect(pairs.last?.target == "Ship it on Friday 199.")  // pasted mid-sentence, so the capital comes back
        #expect(pairs.map(\.input).prefix(32).allSatisfy { $0.hasPrefix("Could") })  // oldest first
    }
}
