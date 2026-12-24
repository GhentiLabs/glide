import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct ContextualSpellingsTests {
    private func edit(_ text: String, from heard: String = "Quinn", to word: String = "Qwen", kind: EditSpan.Kind = .misheard) -> DictationRecord {
        let index = text.split(separator: " ").firstIndex(of: Substring(heard))!
        let change = EditSpan(pastedWords: index..<(index + 1), finalWords: index..<(index + 1), before: heard, after: word, kind: kind)
        return DictationRecord(app: nil, rawTranscript: text, refinedText: text, finalText: text.replacingOccurrences(of: heard, with: word),
                               diff: [change], verdict: .edited)
    }

    private func learn(_ records: [DictationRecord], dictionary: [DictionaryEntry] = []) -> ContextualSpellings {
        ContextualSpellings(records: records, dictionary: dictionary, isCommonWord: { !["qwen", "kewn"].contains($0.lowercased()) })
    }

    @Test func repeatedShortSoundsNeedIndependentEditsAndLocalContext() throws {
        let a = edit("Compare Gemma to Quinn 0.8B")
        let b = edit("Gemma versus Quinn models", kind: .rewrite)
        #expect(learn([a, edit(a.rawTranscript)]).rules.isEmpty)
        let spellings = learn([a, b])
        let rule = try #require(spellings.rules.first)
        let input = "Ask Quinn about the model.\nUse “Quinn” 3.5, or the quinn model."
        #expect(spellings.applying(to: input) == "Ask Quinn about the model.\nUse “Qwen” 3.5, or the Qwen model.")
        #expect(spellings.applying(to: "Quinn, but Gemma’s different") == "Qwen, but Gemma’s different")
        #expect(spellings.applying(to: input, paused: [rule.id]) == input)
        for text in ["Call Quinn tomorrow.", "Quinn. Models are ready.", "Quinn and Gemma went out.", "Quinn's model", "Quinn@example.net", "Quinn or Sarah", "Quinn 42", "@Quinn models", "Quinn. But Gemma tried."] {
            #expect(spellings.applying(to: text) == text)
        }
    }

    @Test func neverOverridesHumanDecisionsOrConflictingEvidence() {
        let a = edit("Use Quinn 3.5")
        let b = edit("Try Quinn models", kind: .rewrite)
        var mine = b, excluded = b, unclear = b, skipped = b, untouched = b, stale = b, cleanup = b
        mine.diff[0] = b.diff[0].decided(.mine)
        excluded.excluded = true
        unclear.diff[0].unclear = true
        skipped.skipReason = .passwordField
        untouched.verdict = .untouched
        stale.rawTranscript = "Try different models"
        cleanup.diff[0] = b.diff[0].decided(.cleanup)
        for record in [mine, excluded, unclear, skipped, untouched, stale, cleanup] {
            #expect(learn([a, record]).rules.isEmpty)
        }
        #expect(learn([a, b, edit("Try Quinn again", to: "Kewn")]).rules.isEmpty)
        #expect(learn([a, b, edit("Use Qwen models", from: "Qwen", to: "Quinn")]).rules.isEmpty)
        #expect(learn([a, b], dictionary: [DictionaryEntry(word: "Quinn")]).rules.isEmpty)
    }

    @Test func unconfirmedRewriteLabelsNeedMoreEvidence() {
        let records = ["Download Quinn 3.5", "Compare Quinn models", "Run Quinn 0.8B locally"].map { text in
            let final = text.replacingOccurrences(of: "Quinn", with: "Qwen")
            return DictationRecord(app: nil, rawTranscript: text, refinedText: text, finalText: final,
                diff: Labeller.label(raw: text, pasted: text, final: final), verdict: .edited)
        }
        #expect(learn(Array(records.prefix(2))).rules.isEmpty)
        #expect(learn(records).applying(to: "Try the Quinn fine-tuned model") == "Try the Qwen fine-tuned model")
        var removed = records
        removed[2].diff.removeAll()
        #expect(learn(removed).rules.isEmpty)
    }

    @Test func twoMentionsFromOneDictationCannotTeachEachOther() {
        let text = "Quinn models versus Quinn 3.5"
        var record = edit(text)
        record.diff.append(EditSpan(pastedWords: 3..<4, finalWords: 3..<4, before: "Quinn", after: "Qwen", kind: .misheard))
        #expect(learn([record]).rules.isEmpty)
        record.diff.removeLast()
        let rules = learn([record, edit("Download Quinn models")])
        #expect(rules.applying(to: text) == "Qwen models versus Quinn 3.5")
    }

    @Test func dictionaryRemovalAndPausingStillTakeEffect() {
        let records = ["the turn model", "try turn models"].map { edit($0, from: "turn", to: "Tern") }
        var term = DictionaryEntry(word: "Tern", heardAs: ["turn"])
        let active = learn(records, dictionary: [term])
        #expect(active.applying(to: "turn left and use the turn model") == "turn left and use the Tern model")
        #expect(learn(records).rules.isEmpty)
        term.revertedIn = [UUID(), UUID()]
        #expect(learn(records, dictionary: [term]).rules.isEmpty)
    }
}
