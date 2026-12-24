import Foundation
import GlideCore

/// A spelling learned from repeated edits, scoped to the phrases where the user used it.
public struct ContextualSpellings: Sendable {
    public struct Rule: Identifiable, Sendable {
        public let heard: String
        public let word: String
        public var id: String { String(Labeller.stableHash(heard.lowercased() + "|" + word.lowercased())) }
        fileprivate let cues: Set<String>
        fileprivate let peers: Set<String>
    }

    private var byWord: [String: Rule] = [:]
    public var rules: [Rule] { byWord.values.sorted { $0.word < $1.word } }

    public init(records: [DictationRecord], dictionary: [DictionaryEntry], isCommonWord: (String) -> Bool) {
        struct Example {
            let id: UUID, heard: String, word: String, transcript: String
            let misheard: Bool
            let cue: String?
            let names: Set<String>
        }
        var examples: [String: [Example]] = [:]
        var replacements: [String: Set<String>] = [:]
        for record in records where record.verdict == .edited && record.skipReason == nil && record.excluded != true {
            let changes = record.diff.filter { span in
                span.pastedWords.count == 1 && span.finalWords.count == 1 && span.unclear != true
            }
            guard !changes.isEmpty, let final = record.finalText else { continue }
            let pasted = Labeller.words(record.refinedText), kept = Labeller.words(final)
            let raw = Labeller.words(record.rawTranscript)
            var checked = false
            for span in changes {
                let heard = Self.bare(span.before), word = Self.bare(span.after)
                let key = heard.lowercased(), target = word.lowercased()
                guard pasted.indices.contains(span.pastedWords.lowerBound), kept.indices.contains(span.finalWords.lowerBound),
                      pasted[span.pastedWords.lowerBound] == span.before, kept[span.finalWords.lowerBound] == span.after,
                      key != target, key.count >= 3, target.count >= 3, key.allSatisfy(\.isLetter), target.allSatisfy(\.isLetter),
                      !Labeller.functionWords.contains(key), !Labeller.functionWords.contains(target) else { continue }
                let sound = Labeller.phoneticKey(key)
                guard sound.count >= 2, sound == Labeller.phoneticKey(target) else { continue }
                replacements[key, default: []].insert(target)
                // A short sound often leaves an automatic rewrite label. Never reinterpret a human choice.
                guard span.kind == .misheard || (span.kind == .rewrite && span.chosen != true && record.confirmed != true) else { continue }
                if !checked {
                    guard Labeller.doubt(record, isMisspelled: { !isCommonWord($0) }) == nil else { break }
                    checked = true
                }
                // Only use a cleanup-altered transcript if each occurrence still has a unique counterpart.
                let written = pasted.indices.filter { Self.bare(pasted[$0]).lowercased() == key }
                let spoken = raw.indices.filter { Self.bare(raw[$0]).lowercased() == key }
                guard written.count == spoken.count, let n = written.firstIndex(of: span.pastedWords.lowerBound) else { continue }
                let i = spoken[n]
                let nearby = raw[max(0, i - 8)..<min(raw.count, i + 9)]
                let names = Set(nearby.filter { $0.first?.isUppercase == true }.map(Self.name))
                examples[key, default: []].append(Example(id: record.id, heard: heard, word: word, transcript: raw.map(Labeller.plain).joined(separator: " "),
                    misheard: span.kind == .misheard, cue: Self.cue(raw, at: i), names: names))
            }
        }
        for (key, group) in examples {
            guard let first = group.first, replacements[key]?.count == 1 else { continue }
            let target = first.word.lowercased()
            let count = min(Set(group.map(\.id)).count, Set(group.map(\.transcript)).count)
            guard count >= 2, group.contains(where: \.misheard) || count >= 3,
                  replacements[target]?.contains(key) != true,
                  !dictionary.contains(where: { $0.word.lowercased() == key && $0.source == .user }) else { continue }
            let word: String
            if let entry = dictionary.first(where: { $0.word.lowercased() == target }) {
                guard Labeller.doubt(entry, isCommonWord: isCommonWord) == nil else { continue }
                word = entry.word
            } else {
                // Longer aliases already go through the dictionary. Forgetting one must stick.
                guard Labeller.isWeakAlias(key), !isCommonWord(target), first.word.first?.isUppercase == true else { continue }
                word = first.word
            }
            var mentions: [String: Set<String>] = [:]
            for example in group {
                for name in example.names where name.count >= 3 && name != key && !Labeller.functionWords.contains(name) {
                    mentions[name, default: []].insert(example.transcript)
                }
            }
            let peers = Set(mentions.filter { $0.value.count >= 2 }.keys)
            let cues = Set(group.compactMap(\.cue))
            if !cues.isEmpty || !peers.isEmpty {
                byWord[key] = Rule(heard: first.heard, word: word, cues: cues, peers: peers)
            }
        }
    }

    private static let punctuation = CharacterSet(charactersIn: ".,;:!?“”‘’\"\'()[]{}")
    private static let comparisons: Set<String> = ["vs", "versus", "or", "but"]

    private static func bare(_ token: String) -> String {
        token.trimmingCharacters(in: punctuation)
    }

    private static func name(_ token: String) -> String {
        let word = bare(token).lowercased()
        return word.hasSuffix("’s") || word.hasSuffix("'s") ? String(word.dropLast(2)) : word
    }

    private static func cue(_ words: [String], at i: Int) -> String? {
        guard words.indices.contains(i + 1), !words[i].contains(where: { ".,;:!?".contains($0) }) else { return nil }
        var next = bare(words[i + 1]).lowercased()
        if next.wholeMatch(of: /v?\d+(\.\d+)+[a-z]*/) != nil { return "<version>" }
        if next.contains("-"), words.indices.contains(i + 2), !words[i + 1].contains(where: { ".,;:!?".contains($0) }) {
            next = bare(words[i + 2]).lowercased()
        }
        guard next.count >= 3, next.allSatisfy(\.isLetter), !Labeller.functionWords.contains(next), !comparisons.contains(next) else { return nil }
        return next.count > 4 && next.hasSuffix("s") && !next.hasSuffix("ss") ? String(next.dropLast()) : next
    }

    public func applying(to text: String, paused: Set<String> = []) -> String {
        guard !byWord.isEmpty else { return text }
        let ranges = text.ranges(of: /\S+/)
        let words = ranges.map { String(text[$0]) }
        var result = text
        for i in words.indices.reversed() {
            let heard = Self.bare(words[i])
            guard let rule = byWord[heard.lowercased()], !paused.contains(rule.id) else { continue }
            let matches = Self.cue(words, at: i).map(rule.cues.contains) == true
            // A comparison can identify the subject even when the version or noun is omitted.
            let compared = words.indices.contains(i + 2) && !words[i].contains(where: { ".;:!?".contains($0) })
                && Self.comparisons.contains(words[i + 1].lowercased()) && words[i + 2].first?.isUppercase == true
                && rule.peers.contains(Self.name(words[i + 2]))
            guard matches || compared, let range = text[ranges[i]].range(of: heard) else { continue }
            result.replaceSubrange(range, with: rule.word)
        }
        return result
    }
}
