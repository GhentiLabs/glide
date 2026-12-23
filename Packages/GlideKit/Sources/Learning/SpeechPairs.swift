import Foundation
import GlideCore

extension Labeller {
    /// Keep the recording and the user's verbatim correction together. Never teach from a rewrite,
    /// a spelling the user forgot or paused, or an unconfirmed guess with no acoustic check.
    public static func speechPairs(from records: [DictationRecord], dictionary: [DictionaryEntry],
                                   hasAudio: (UUID) -> Bool, isCommonWord: (String) -> Bool) -> [SpeechPair] {
        let active = dictionary.filter { doubt($0, isCommonWord: isCommonWord) == nil }
        let corrections = records.compactMap { record -> SpeechPair? in
            guard record.verdict == .edited, record.skipReason == nil, record.excluded != true,
                  record.diff.contains(where: { $0.cause == .misheard }), hasAudio(record.id),
                  doubt(record, isMisspelled: { !isCommonWord($0) }) == nil else { return nil }
            let raw = words(record.rawTranscript), pasted = words(record.refinedText)
            let place = places(of: pasted, in: raw)
            var fixes: [SpeechPair.Fix] = []
            var spoken = raw, end = raw.count
            for span in record.diff.sorted(by: { $0.pastedWords.lowerBound > $1.pastedWords.lowerBound }) where span.cause == .misheard {
                let reviewed = span.chosen == true || record.confirmed == true || record.finalSource == .history
                guard reviewed || record.labellerVersion == version,
                      span.pastedWords.lowerBound >= 0, span.pastedWords.upperBound <= pasted.count else { continue }
                let range = place(span.pastedWords)
                let heard = raw[range].map(plain)
                let word = span.after.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
                guard !range.isEmpty, range.upperBound <= end, !heard.contains(""), !isWeakAlias(heard.joined(separator: " ")),
                      range.count <= maxMisheardWords, !word.isEmpty, words(word).count <= maxMisheardWords,
                      heard != words(word).map(plain) else { continue }
                let entry = active.first { $0.word.caseInsensitiveCompare(word) == .orderedSame }
                if vocabulary(from: [span], isCommonWord: isCommonWord).first != nil && entry == nil { continue }
                fixes.append(.init(heard: heard, word: entry?.word ?? word, reviewed: reviewed))
                spoken.replaceSubrange(range, with: words(span.after))
                end = range.lowerBound
            }
            guard !fixes.isEmpty else { return nil }
            let vouched = record.confirmed == true || record.finalSource == .history || record.diff.contains { $0.chosen == true }
            let target = vouched ? record.saidText ?? spoken.joined(separator: " ") : spoken.joined(separator: " ")
            guard !normalizedWords(target).isEmpty, normalizedWords(target) != normalizedWords(record.rawTranscript) else { return nil }
            return SpeechPair(id: record.id, target: target, fixes: fixes, heldOut: isHeldOut(record.rawTranscript))
        }
        guard corrections.count >= minimumSpeechCorrections, corrections.contains(where: \.heldOut),
              corrections.contains(where: { !$0.heldOut }) else { return [] }
        let controls = untouched(in: records.filter { $0.verdict == .untouched && hasAudio($0.id) }, limit: 2 * corrections.count).map {
            SpeechPair(id: $0.id, target: $0.rawTranscript, fixes: [], heldOut: isHeldOut($0.rawTranscript))
        }
        return corrections + controls
    }
}
