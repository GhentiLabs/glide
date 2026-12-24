import Foundation
import GlideCore

extension Labeller {
    static let teaches: Set<EditSpan.Kind> = [.cleanup, .formatting, .restored]

    /// Why a fix may be bad data for training.
    public enum Doubt: Sendable, Equatable {
        /// A word the fix put in isn't spelled right: a typo, or the field was read before the user finished typing.
        case misspelled(String)
        /// Most of the dictation changed, so the field Glide read may hold other text.
        case mostlyChanged
        /// Training couldn't fit it while it fit the rest.
        case hardToLearn
        /// The new word sounds like what Glide wrote, but the recording doesn't bear it out.
        case unclear(String)
    }

    /// Why `record` might teach the wrong thing, or nil when it looks fine. A fix the user confirmed or ruled out is never
    /// doubted, and one edited in Glide only over a word the recording doesn't bear out.
    public static func doubt(_ record: DictationRecord, isMisspelled: (String) -> Bool) -> Doubt? {
        guard record.excluded != true, record.confirmed != true else { return nil }
        if record.finalSource != .history, let doubt = doubt(readFromField: record, isMisspelled: isMisspelled) { return doubt }
        // Only worth asking about when the answer would teach a word.
        let unclear = record.diff.filter { $0.unclear == true }.map(\.settled)
        return vocabulary(from: unclear, isCommonWord: { !isMisspelled($0) }).first.map { .unclear($0.word) }
    }

    private static func doubt(readFromField record: DictationRecord, isMisspelled: (String) -> Bool) -> Doubt? {
        if record.hardToLearn == true { return .hardToLearn }
        let teaching = record.diff.filter { $0.kind != .rewrite && $0.kind != .addition }
        guard record.verdict == .edited, let final = record.finalText, !teaching.isEmpty else { return nil }
        // A word already in the transcript was only reformatted, so only words the user newly typed are checked. Misheard
        // fixes bring in names a spell checker doesn't know, so there a misspelling counts only when it is the start of a
        // word that was said: the field was read mid-word, and the vocabulary would learn the stub.
        let said = words(record.rawTranscript).map(plain)
        // A truncated word can look like a rewrite, even alongside a genuine formatting fix.
        for span in record.diff where span.kind != .addition {
            for word in words(span.after) {
                let bare = word.trimmingCharacters(in: .punctuationCharacters.union(.symbols)), key = plain(bare)
                guard bare.contains(where: \.isLetter), !bare.contains(where: \.isNumber), !said.contains(key), isMisspelled(bare) else { continue }
                if teaches.contains(span.kind) || said.contains(where: { $0.count > key.count && $0.hasPrefix(key) }) { return .misspelled(bare) }
            }
        }
        let pasted = words(record.refinedText).map(plain)
        let changed = changedRuns(pasted, words(final).map(plain)).reduce(0) { $0 + max($1.pasted.count, $1.final.count) }
        // shortcut: a fixed 60% from looking at made-up examples; retune once real flags have been reviewed.
        if pasted.count >= 5, Double(changed) > 0.6 * Double(pasted.count) { return .mostlyChanged }
        return nil
    }
}
