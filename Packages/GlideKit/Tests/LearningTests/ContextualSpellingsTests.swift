import Foundation
import GlideCore
import Testing
@testable import Learning

@Suite struct ContextualSpellingsTests {
    private func edit(_ text: String, from heard: String = "Quinn", to word: String = "Qwen", kind: EditSpan.Kind = .misheard) -> DictationRecord {
        let start = text.range(of: heard)!.lowerBound
        let i = text[..<start].split(separator: " ").count
        let change = EditSpan(pastedWords: i..<(i + Labeller.words(heard).count), finalWords: i..<(i + Labeller.words(word).count),
                              before: heard, after: word, kind: kind)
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

    @Test func phrasesRespectContextAndWordBoundaries() {
        let records = ["install pie torch locally", "the pie torch library"].map { edit($0, from: "pie torch", to: "PyTorch") }
            + ["run Quin3ASR locally", "the Quin3ASR model"].map { edit($0, from: "Quin3ASR", to: "Qwen 3 ASR") }
        let rules = learn(records, dictionary: [DictionaryEntry(word: "PyTorch"), DictionaryEntry(word: "Qwen 3 ASR")])
        #expect(rules.applying(to: "Install “pie  torch,” then run Quin3ASR.") == "Install “PyTorch,” then run Qwen 3 ASR.")
        #expect(rules.applying(to: "The pie torch library and Quin3ASR model") == "The PyTorch library and Qwen 3 ASR model")
        for unchanged in ["use a pie torch in the kitchen", "install pie. Torch", "install pie\ntorch", "install pie torches", "run Quin4ASR locally"] {
            #expect(rules.applying(to: unchanged) == unchanged)
        }
        #expect(learn(records).rules.isEmpty)
    }

    @Test func longestPhraseWinsWithoutCascading() {
        let short = ["try Quinn models", "enable Quinn 3.5"].map { edit($0) }
        let long = ["try Quinn models locally", "enable Quinn models now"].map { edit($0, from: "Quinn models", to: "QwenModels") }
        let rules = learn(short + long, dictionary: [DictionaryEntry(word: "QwenModels")])
        #expect(rules.applying(to: "Try Quinn models locally, then Quinn 3.5") == "Try QwenModels locally, then Qwen 3.5")
    }

    @Test func distinctiveJoiningAndDecimalUnitsAreLearnedFromRepeatedEdits() {
        let alpha = ["read alpha XIV", "check alpha XIV articles", "the alpha XIV connector"].map {
            edit($0, from: "alpha XIV", to: "AlphaXIV", kind: .formatting)
        }
        let decimal = ["load point eight B", "the point eight B model", "export point eight B today"].map {
            edit($0, from: "point eight B", to: "0.8B", kind: .rewrite)
        }
        let rules = learn(alpha + decimal)
        #expect(rules.applying(to: "See (alpha XIV), then try point eight B.") == "See (AlphaXIV), then try 0.8B.")
        for text in ["one point eight B", "1 point eight B", "point nine B", "point eight M", "alpha. XIV"] {
            #expect(rules.applying(to: text) == text)
        }
        #expect(learn(decimal.map { row in
            edit(row.rawTranscript, from: "point eight B", to: "0.9B")
        }, dictionary: [DictionaryEntry(word: "0.9B")]).rules.isEmpty)
        var chosen = alpha
        chosen[0].diff[0] = chosen[0].diff[0].decided(.cleanup)
        #expect(learn(chosen).rules.isEmpty)
        let reverse = edit("keep 0.8B spoken", from: "0.8B", to: "point eight B")
        #expect(learn(decimal + [reverse]).rules.isEmpty)
    }

    @Test func technicalFormattingUsesTheSpokenValueBeforeCleanup() {
        var rows = ["load point 8 B", "try point 8 B now", "the point 8 B model"].map { text in
            var row = edit(text, from: "point 8 B", to: "0.8B", kind: .rewrite)
            row.rawTranscript = text.replacingOccurrences(of: "point 8", with: "point eight")
            return row
        }
        #expect(learn(rows).applying(to: "try point eight B") == "try 0.8B")
        rows[0].rawTranscript = "load point nine B"
        #expect(learn(rows).rules.isEmpty)
    }

    @Test func aLongerMatchCannotHideAnUnsafeShorterRule() {
        let short = ["try Quinn models", "enable Quinn 3.5"].map { edit($0) }
        let long = ["try Quinn models locally", "enable Quinn models now"].map { edit($0, from: "Quinn models", to: "QwenModels") }
        let controls = (1...3).map { DictationRecord(app: nil, rawTranscript: "try Quinn models locally \($0)", refinedText: "", verdict: .untouched) }
        #expect(learn(short + long + controls, dictionary: [DictionaryEntry(word: "QwenModels")]).rules.isEmpty)
    }

    @Test func untouchedUsesCanVetoButNeverTeachAPhrase() {
        let records = ["explore deep sea research", "use deep sea models"].map { edit($0, from: "deep sea", to: "DeepSeek") }
        let controls = (1...3).map { DictationRecord(app: nil, rawTranscript: "deep sea research trip \($0)", refinedText: "", verdict: .untouched) }
        let entry = DictionaryEntry(word: "DeepSeek", heardAs: ["Deep Sea"])
        #expect(learn(records, dictionary: [entry]).applying(to: "deep sea research") == "DeepSeek research")
        #expect(learn(records + controls, dictionary: [entry]).rules.isEmpty)
        #expect(learn([records[0]] + controls, dictionary: [entry]).rules.isEmpty)
    }
}
