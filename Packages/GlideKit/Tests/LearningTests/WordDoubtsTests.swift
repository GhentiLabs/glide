import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct WordDoubtsTests {
    private let isCommonWord: (String) -> Bool = { ["maple", "staging"].contains($0) }

    private func learned(_ word: String, heard: String) -> DictionaryEntry {
        DictionaryEntry(word: word, heardAs: [heard], source: .learned)
    }

    @Test func aTwoLetterSoundIsNotAMishearing() {
        let spans = Labeller.label(raw: "tell all he said yes", pasted: "tell all he said yes", final: "tell Ollie said yes")
        #expect(!spans.contains { $0.kind == .misheard })
    }

    @Test func functionWordsNeverBecomeAnAlias() {
        let span = EditSpan(pastedWords: 0..<2, finalWords: 0..<1, before: "is it", after: "Zephyrine", kind: .misheard)
        #expect(Labeller.vocabulary(from: [span], isCommonWord: isCommonWord).isEmpty)
        #expect(Labeller.isWeakAlias("is it") && !Labeller.isWeakAlias("zeffer een"))
    }

    @Test func aCapitalisedEverydayWordWaitsForTheUser() {
        #expect(Labeller.doubt(learned("Maple", heard: "may pull"), isCommonWord: isCommonWord) == .commonWord)
        var kept = learned("Maple", heard: "may pull")
        kept.confirmed = true
        #expect(Labeller.doubt(kept, isCommonWord: isCommonWord) == nil)
        #expect(Labeller.doubt(DictionaryEntry(word: "Maple"), isCommonWord: isCommonWord) == nil)  // added by the user
        #expect(Labeller.doubt(learned("Zephyrine", heard: "zeffer een"), isCommonWord: isCommonWord) == nil)
    }

    @Test func aWordLearnedFromAWeakSoundWaits() {
        #expect(Labeller.doubt(learned("Zephyrine", heard: "is it"), isCommonWord: isCommonWord) == .weakAlias("is it"))
    }

    @Test func changingAWordBackPausesItEvenIfKept() {
        var entry = DictionaryEntry(word: "Zephyrine", source: .user)
        entry.confirmed = true
        entry.revertedIn = [UUID()]
        #expect(Labeller.doubt(entry, isCommonWord: isCommonWord) == nil)
        entry.revertedIn?.append(UUID())
        #expect(Labeller.doubt(entry, isCommonWord: isCommonWord) == .changedBack(2))
    }

    @Test func aBoostedWordTheUserTookOutCountsAsAChangeBack() {
        let entry = learned("Zephyrine", heard: "zeffer een")
        var record = DictationRecord(app: nil, rawTranscript: "the Zephyrine build passed", refinedText: "the Zephyrine build passed",
                                     finalText: "the staging build passed")
        record.verdict = .edited
        #expect(Labeller.reverts(of: [entry], in: record) == [entry.id])

        var kept = record
        kept.finalText = "the Zephyrine build passed today"
        #expect(Labeller.reverts(of: [entry], in: kept).isEmpty)

        var teacher = entry
        teacher.record = record.id  // the fix that taught the word isn't a change back
        #expect(Labeller.reverts(of: [teacher], in: record).isEmpty)
    }
}
