import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct SpeechPairsTests {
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
        #expect(data.last?.corrected == false)
        #expect(data.last?.target == records[7].rawTranscript)
        #expect(data.first?.heldOut == data.last?.heldOut)
    }
}
