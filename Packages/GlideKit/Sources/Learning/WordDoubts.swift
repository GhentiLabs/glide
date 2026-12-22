import Foundation
import GlideCore

extension Labeller {
    /// Why a learned word may do more harm than good when boosted.
    public enum WordDoubt: Sendable, Equatable {
        /// An everyday word, learned only because it was capitalised, so boosting it can replace words the user meant.
        case commonWord
        /// Learned from a sound too weak to match safely, like "is it".
        case weakAlias(String)
        /// The user changed it back this many times after the recognizer wrote it.
        case changedBack(Int)
    }

    /// Changing a word back this often pauses it, even after the user kept it.
    public static let revertsToPause = 2

    /// Why `entry` shouldn't be boosted until the user checks it, or nil when it can be. Words the user added are trusted
    /// until they keep changing them back.
    public static func doubt(_ entry: DictionaryEntry, isCommonWord: (String) -> Bool) -> WordDoubt? {
        let reverts = entry.revertedIn?.count ?? 0
        if reverts >= revertsToPause { return .changedBack(reverts) }
        guard entry.source == .learned, entry.confirmed != true else { return nil }
        let word = entry.word.trimmingCharacters(in: .punctuationCharacters)
        if !word.contains(" "), !word.dropFirst().contains(where: \.isUppercase), !word.contains(where: \.isNumber),
            isCommonWord(word.lowercased()) {
            return .commonWord
        }
        if let weak = entry.heardAs.first(where: isWeakAlias), entry.heardAs.allSatisfy(isWeakAlias) { return .weakAlias(weak) }
        return nil
    }

    /// Vocabulary words the recognizer wrote in `record` that the user's fix took out again. The fix that taught a word
    /// doesn't count against it.
    public static func reverts(of dictionary: [DictionaryEntry], in record: DictationRecord) -> [UUID] {
        guard record.verdict == .edited, let final = record.finalText else { return [] }
        let raw = words(record.rawTranscript).map(plain), kept = words(final).map(plain)
        return dictionary.filter { entry in
            let word = words(entry.word).map(plain)
            return entry.record != record.id && contains(raw, word) && !contains(kept, word)
        }.map(\.id)
    }

    /// Whether a fix other than `id` still teaches `word`, from `heard` if given.
    public static func isTaught(
        _ word: String, from heard: String? = nil, besides id: UUID, in records: [DictationRecord], isCommonWord: (String) -> Bool
    ) -> Bool {
        records.contains { record in
            record.id != id && record.excluded != true && vocabulary(from: record.diff, isCommonWord: isCommonWord).contains {
                $0.word.caseInsensitiveCompare(word) == .orderedSame && (heard.map($0.heardAs.caseInsensitiveCompare) ?? .orderedSame) == .orderedSame
            }
        }
    }
}
