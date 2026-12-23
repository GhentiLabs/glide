import Foundation
import GlideCore

extension Labeller {
    /// Fewer corrections than this is too little to learn from.
    public static let minimumCorrections = 5

    /// Edits the cleanup model can learn from the transcript alone.
    static let teaches: Set<EditSpan.Kind> = [.cleanup, .formatting, .restored]

    /// What the cleanup model can learn from history, oldest first: each transcript with the text the user kept, and whether
    /// it is held out to judge training and whether the user corrected it. A correction is an edit with at least one fix to cleanup, formatting or words the
    /// cleanup model wrongly dropped; its misheard words, rewrites and additions go back to what was pasted, since the model
    /// can't know them from the transcript. Dictations kept as pasted are mixed in, up to twice as many as the corrections,
    /// so the add-on doesn't forget what already worked. Doubted records wait until the user checks them, and transcripts
    /// the model doesn't `fit` are left out: it passes those through without cleaning. Nothing is returned until there are
    /// enough corrections, one of them held out.
    public static func cleanupPairs(
        from records: [DictationRecord], isMisspelled: (String) -> Bool, fits: (String) -> Bool = { _ in true }
    ) -> [(id: UUID, input: String, target: String, heldOut: Bool, corrected: Bool)] {
        let usable = records.filter {
            $0.excluded != true && $0.skipReason == nil && ($0.style ?? .natural) == .natural && !$0.rawTranscript.isEmpty
                && fits($0.rawTranscript) && doubt($0, isMisspelled: isMisspelled) == nil
        }
        let corrections = usable.compactMap { record -> (DictationRecord, String)? in
            guard record.verdict == .edited, record.diff.contains(where: { teaches.contains($0.kind) }),
                let target = teachableTarget(record).map({ written($0, for: record) }),
                target != written(record.refinedText, for: record)  // the fix it teaches may be undone pasting mid-sentence
            else { return nil }
            return (record, target)
        }
        let corrected = Set(corrections.map(\.0.id))
        guard corrections.count >= minimumCorrections, corrections.contains(where: { isHeldOut($0.0.rawTranscript) }),
              corrections.contains(where: { !isHeldOut($0.0.rawTranscript) }) else { return [] }
        let kept = untouched(in: usable, limit: 2 * corrections.count).map { ($0, written($0.refinedText, for: $0)) }
        return (corrections + kept).sorted { $0.0.time < $1.0.time }.map { record, target in
            (record.id, record.rawTranscript, target, isHeldOut(record.rawTranscript), corrected.contains(record.id))
        }
    }

    /// If the most recent controls are all training examples, bring in a reserved one
    /// from further back. Never move a transcript between training and evaluation.
    static func untouched(in records: [DictationRecord], limit: Int) -> [DictationRecord] {
        let usable = records.filter {
            $0.verdict == .untouched && $0.skipReason == nil && $0.excluded != true && !$0.rawTranscript.isEmpty
        }.sorted { $0.time > $1.time }
        var kept = Array(usable.prefix(limit))
        if !kept.contains(where: { isHeldOut($0.rawTranscript) }),
           let test = usable.dropFirst(limit).first(where: { isHeldOut($0.rawTranscript) }) {
            kept[kept.count - 1] = test
        }
        return kept
    }

    /// `text` as the model should write it for `record`'s transcript alone: pasting mid-sentence lowercases the first word.
    static func written(_ text: String, for record: DictationRecord) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard record.rawTranscript.first?.isUppercase == true, let first = text.first, first.isLowercase else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// One transcript in five judges training rather than teaching it. Decided by the text, so a dictation stays on the same
    /// side every night (a kept add-on is never judged on what it trained on) and repeats of one sentence never straddle.
    static func isHeldOut(_ transcript: String) -> Bool { stableHash(transcript) % 5 == 0 }

    /// Tells a correction from the ones an earlier run already learned from; fixing the same dictation again makes a new one.
    public static func fingerprint(_ id: UUID, target: String) -> UInt64 { stableHash(id.uuidString + target) }

    /// FNV-1a: Swift's own hash is seeded per launch.
    private static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }

    /// The kept text with only the fixes the cleanup model can learn: spans of any other kind go back to what was pasted.
    /// Nil when the labels don't match the text.
    static func teachableTarget(_ record: DictationRecord) -> String? {
        guard let final = record.finalText else { return nil }
        let others = record.diff.filter { !teaches.contains($0.kind) }.sorted { $0.finalWords.lowerBound < $1.finalWords.lowerBound }
        if others.isEmpty { return final }
        let pasted = words(record.refinedText), spots = final.ranges(of: /\S+/)
        var out = "", cursor = final.startIndex
        for span in others {
            guard span.pastedWords.lowerBound >= 0, span.finalWords.lowerBound >= 0,
                span.pastedWords.upperBound <= pasted.count, span.finalWords.upperBound <= spots.count else { return nil }
            var back = pasted[span.pastedWords].joined(separator: " ")
            var start: String.Index, end: String.Index
            if span.finalWords.isEmpty {
                // Words the user deleted go back in front of the word that followed them.
                start = span.finalWords.lowerBound < spots.count ? spots[span.finalWords.lowerBound].lowerBound : final.endIndex
                end = start
                back = start == final.endIndex ? " " + back : back + " "
            } else {
                start = spots[span.finalWords.lowerBound].lowerBound
                end = spots[span.finalWords.upperBound - 1].upperBound
                // Words the user added come out with the space after them, or before them at the end.
                if back.isEmpty {
                    if span.finalWords.upperBound < spots.count {
                        end = spots[span.finalWords.upperBound].lowerBound
                    } else if span.finalWords.lowerBound > 0 {
                        start = spots[span.finalWords.lowerBound - 1].upperBound
                    }
                }
            }
            guard start >= cursor else { return nil }
            out += final[cursor..<start] + back
            cursor = end
        }
        return out + final[cursor...]
    }
}
