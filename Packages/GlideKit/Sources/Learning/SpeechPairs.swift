import Foundation
import GlideCore

extension Labeller {
    /// Field edits can be changes of mind. A single automatic label never proves a new pronunciation.
    public static func speechPairs(from records: [DictationRecord], dictionary: [DictionaryEntry],
                                   hasAudio: (UUID) -> Bool, isCommonWord: (String) -> Bool) -> [SpeechPair] {
        let active = dictionary.filter { doubt($0, isCommonWord: isCommonWord) == nil }
        typealias Change = (raw: Range<Int>, heard: [String], word: String, reviewed: Bool)
        var support: [String: Set<UUID>] = [:]
        let candidates = records.compactMap { record -> (DictationRecord, [Change])? in
            guard record.verdict == .edited, record.skipReason == nil, record.excluded != true,
                  record.diff.contains(where: { $0.cause == .misheard }), hasAudio(record.id),
                  doubt(record, isMisspelled: { !isCommonWord($0) }) == nil else { return nil }
            let raw = words(record.rawTranscript), pasted = words(record.refinedText)
            let place = places(of: pasted, in: raw)
            var changes: [Change] = [], end = 0
            for span in record.diff.sorted(by: { $0.pastedWords.lowerBound < $1.pastedWords.lowerBound }) where span.cause == .misheard {
                let reviewed = span.chosen == true || record.confirmed == true || record.finalSource == .history
                guard reviewed || record.labellerVersion == version,
                      span.pastedWords.lowerBound >= 0, span.pastedWords.upperBound <= pasted.count else { continue }
                let range = place(span.pastedWords)
                let heard = raw[range].map(plain)
                let word = span.after.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
                guard !range.isEmpty, range.lowerBound >= end, !heard.contains(""), !isWeakAlias(heard.joined(separator: " ")),
                      range.count <= maxMisheardWords, !normalizedWords(word).isEmpty, words(word).count <= maxMisheardWords,
                      heard != words(word).map(plain) else { continue }
                let entry = active.first { $0.word.caseInsensitiveCompare(word) == .orderedSame }
                if entry == nil && (!reviewed || !vocabulary(from: [span], isCommonWord: isCommonWord).isEmpty) { continue }
                changes.append((range, heard, entry?.word ?? word, reviewed))
                if !isHeldOut(record.rawTranscript) { support[word.lowercased(), default: []].insert(record.id) }
                end = range.upperBound
            }
            return changes.isEmpty ? nil : (record, changes)
        }

        let corrections = candidates.compactMap { record, changes -> SpeechPair? in
            let raw = words(record.rawTranscript)
            var fixes: [SpeechPair.Fix] = [], spoken: [String] = [], cursor = 0
            for change in changes {
                let sources = support[change.word.lowercased()] ?? []
                guard change.reviewed || sources.contains(where: { $0 != record.id }) else { continue }
                spoken += raw[cursor..<change.raw.lowerBound]
                let start = normalizedWords(spoken.joined(separator: " ")).count
                let range = start..<(start + normalizedWords(change.word).count)
                var context: SpeechPair.Context?
                if change.heard.count == 1, isCommonWord(change.heard[0]) {
                    func neighbor(_ i: Int) -> String? {
                        guard raw.indices.contains(i) else { return nil }
                        // Match the actual word. Even a short sound like “app” can disambiguate a name.
                        let key = plain(raw[i])
                        return key.count >= 3 && !functionWords.contains(key) ? key : nil
                    }
                    context = .init(before: neighbor(change.raw.lowerBound - 1), after: neighbor(change.raw.upperBound))
                }
                fixes.append(.init(heard: change.heard, word: change.word, reviewed: change.reviewed, range: range, context: context))
                spoken.append(change.word)
                cursor = change.raw.upperBound
            }
            guard !fixes.isEmpty else { return nil }
            let target = (spoken + raw[cursor...]).joined(separator: " ")
            guard normalizedWords(target) != normalizedWords(record.rawTranscript) else { return nil }
            return SpeechPair(id: record.id, target: target, fixes: fixes, heldOut: isHeldOut(record.rawTranscript))
        }
        let correctedInputs = Set(candidates.map { $0.0.rawTranscript })
        // Include older uses of ambiguous words, even when they fell outside the recent sample.
        let ambiguous = Set(corrections.flatMap(\.fixes).filter { $0.context != nil }.map { $0.heard[0] })
        let controls = records.filter {
            $0.verdict == .untouched && $0.skipReason == nil && $0.excluded != true && !$0.rawTranscript.isEmpty
                && !correctedInputs.contains($0.rawTranscript) && hasAudio($0.id)
        }.sorted { $0.time > $1.time }.enumerated().compactMap { i, record -> SpeechPair? in
            guard i < 2 * corrections.count || words(record.rawTranscript).contains(where: { ambiguous.contains(plain($0)) }) else { return nil }
            return SpeechPair(id: record.id, target: record.rawTranscript, fixes: [], heldOut: true)
        }
        return corrections + controls
    }
}
