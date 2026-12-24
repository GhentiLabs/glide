import Foundation
import GlideCore

/// A spelling learned from repeated edits, scoped to the phrases where the user used it.
public struct ContextualSpellings: Sendable {
    public struct Rule: Identifiable, Sendable {
        public let heard: String
        public let word: String
        public var id: String { String(Labeller.stableHash(heard.lowercased() + "|" + word.lowercased())) }
        fileprivate let preceding, cues, peers: Set<String>
        fileprivate let formatting: Bool
    }

    private var byPhrase: [String: Rule] = [:]
    private var starts: [String: Int] = [:]
    public var rules: [Rule] { byPhrase.values.sorted { ($0.word, $0.heard) < ($1.word, $1.heard) } }

    public init(records: [DictationRecord], dictionary: [DictionaryEntry], isCommonWord: (String) -> Bool) {
        struct Example {
            let id: UUID, heard: String, word: String, transcript: String
            let misheard: Bool
            let before, after: String?
            let names: Set<String>
        }
        var examples: [String: [Example]] = [:]
        var replacements: [String: Set<String>] = [:]
        let active = dictionary.filter { Labeller.doubt($0, isCommonWord: isCommonWord) == nil }
        let known = Set(active.map { $0.word.lowercased() })
        let lengths = 1...Labeller.maxMisheardWords
        for record in records where record.verdict == .edited && record.skipReason == nil && record.excluded != true {
            let changes = record.diff.filter { span in
                lengths.contains(span.pastedWords.count) && lengths.contains(span.finalWords.count) && span.unclear != true
            }
            guard !changes.isEmpty, let final = record.finalText else { continue }
            let pasted = Labeller.words(record.refinedText), kept = Labeller.words(final)
            let raw = Labeller.words(record.rawTranscript)
            var checked = false
            for span in changes {
                guard span.pastedWords.lowerBound >= 0, span.pastedWords.upperBound <= pasted.count,
                      span.finalWords.lowerBound >= 0, span.finalWords.upperBound <= kept.count,
                      pasted[span.pastedWords].joined(separator: " ") == span.before,
                      kept[span.finalWords].joined(separator: " ") == span.after else { continue }
                let heard = Self.bare(span.before), word = Self.bare(span.after)
                let key = heard.lowercased(), target = word.lowercased()
                guard key != target, key.count >= 3, target.count >= 3,
                      !Labeller.words(key).allSatisfy(Labeller.functionWords.contains),
                      !Labeller.words(target).allSatisfy(Labeller.functionWords.contains) else { continue }
                let formatting = Self.sameNotation(key, target)
                if !formatting && Self.sameNotation(target, key) {
                    replacements[key, default: []].insert(target)
                    continue
                }
                guard formatting || Self.soundsAlike(key, target, dictionary: active) else { continue }
                replacements[key, default: []].insert(target)
                // A short sound often leaves an automatic rewrite label. Never reinterpret a human choice.
                let automatic = span.chosen != true && record.confirmed != true
                guard span.kind == .misheard || (automatic && (span.kind == .rewrite || (formatting && span.kind == .formatting))) else { continue }
                if !checked {
                    guard Labeller.doubt(record, isMisspelled: { !known.contains($0.lowercased()) && !isCommonWord($0) }) == nil else { break }
                    checked = true
                }
                // Only use a cleanup-altered transcript if each occurrence still has a unique counterpart.
                let width = span.pastedWords.count
                let written = Self.occurrences(of: key, width: width, in: pasted)
                let spoken = Self.occurrences(of: key, width: width, in: raw, decimal: formatting && target.contains(".") ? target : nil)
                guard written.count == spoken.count, let n = written.firstIndex(of: span.pastedWords.lowerBound) else { continue }
                let i = spoken[n], end = i + width
                let source = Self.bare(raw[i..<end].joined(separator: " "))
                let rawKey = source.lowercased()
                replacements[rawKey, default: []].insert(target)
                let nearby = raw[max(0, i - 8)..<min(raw.count, end + 8)]
                let names = Set(nearby.filter { $0.first?.isUppercase == true }.map(Self.name))
                let before = width > 1 || span.finalWords.count > 1 ? Self.preceding(raw, at: i) : nil
                examples[rawKey, default: []].append(Example(id: record.id, heard: source, word: word,
                    transcript: raw.map(Labeller.plain).joined(separator: " "), misheard: span.kind == .misheard,
                    before: before, after: Self.cue(raw, at: end - 1), names: names))
            }
        }
        var support: [String: Int] = [:]
        for (key, group) in examples {
            guard let first = group.first, replacements[key]?.count == 1 else { continue }
            let target = first.word.lowercased()
            let formatting = Self.sameNotation(key, target)
            let count = min(Set(group.map(\.id)).count, Set(group.map(\.transcript)).count)
            guard count >= 2, group.contains(where: \.misheard) || count >= 3,
                  replacements[target]?.contains(key) != true,
                  !dictionary.contains(where: { $0.word.lowercased() == key && $0.source == .user }) else { continue }
            let word: String
            if let entry = dictionary.first(where: { $0.word.lowercased() == target }) {
                guard known.contains(target) else { continue }
                word = entry.word
            } else {
                // Normal aliases already go through the dictionary. Forgetting one must stick.
                guard (formatting && first.word.dropFirst().contains(where: \.isUppercase))
                    || (Labeller.isWeakAlias(key) && !isCommonWord(target) && first.word.first?.isUppercase == true) else { continue }
                word = first.word
            }
            var mentions: [String: Set<String>] = [:]
            for example in group {
                for name in example.names where name.count >= 3 && name != key && !Labeller.functionWords.contains(name) {
                    mentions[name, default: []].insert(example.transcript)
                }
            }
            let peers = Set(mentions.filter { $0.value.count >= 2 }.keys)
            let cues = Set(group.compactMap(\.after)), preceding = Set(group.compactMap(\.before))
            guard formatting || !preceding.isEmpty || !cues.isEmpty || !peers.isEmpty else { continue }
            let tokens = Labeller.words(key)
            guard let start = tokens.first else { continue }
            byPhrase[key] = Rule(heard: first.heard, word: word, preceding: preceding,
                                 cues: cues, peers: peers, formatting: formatting)
            starts[start] = max(starts[start] ?? 0, tokens.count)
            support[key] = count
        }
        // Untouched drafts can contain misses. Veto a rule if it would change more of them than distinct corrections support it.
        guard !byPhrase.isEmpty else { return }
        for record in records where record.verdict == .untouched && record.skipReason == nil && record.excluded != true {
            for key in Set(matches(in: record.rawTranscript, includeOverlaps: true).map(\.key)) {
                support[key, default: 0] -= 1
            }
        }
        for (key, balance) in support where balance < 0 { byPhrase.removeValue(forKey: key) }
    }

    private static func occurrences(of key: String, width: Int, in words: [String], decimal: String? = nil) -> [Int] {
        words.indices.filter { i in
            guard i + width <= words.count else { return false }
            let phrase = bare(words[i..<(i + width)].joined(separator: " ")).lowercased()
            return phrase == key || decimal.map { sameNotation(phrase, $0) } == true
        }
    }

    private static func soundsAlike(_ key: String, _ target: String, dictionary: [DictionaryEntry]) -> Bool {
        guard (key + target).allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
              key.filter(\.isNumber) == target.filter(\.isNumber) else { return false }
        let sound = Labeller.phoneticKey(key)
        guard sound.count >= 2 else { return false }
        if sound == Labeller.phoneticKey(target) { return true }
        return (key.contains(" ") || target.contains(" ")) && dictionary.contains {
            $0.word.lowercased() == target && $0.heardAs.contains { $0.lowercased() == key }
        }
    }

    /// Word boundaries and a spoken decimal can change, never the quantity or unit.
    private static func sameNotation(_ key: String, _ target: String) -> Bool {
        if key.filter({ $0 != " " }) == target.filter({ $0 != " " }) {
            return (key + target).allSatisfy { $0.isLetter || $0.isNumber || $0 == " " }
        }
        let parts = Labeller.words(key)
        guard key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
              let point = parts.firstIndex(of: "point"), point <= 1, point + 3 == parts.count,
              let unit = parts.last, unit.count == 1, unit.allSatisfy(\.isLetter) else { return false }
        let whole = point == 0 ? "0" : Labeller.folded(parts[0])
        let fraction = Labeller.folded(parts[point + 1])
        return whole.wholeMatch(of: /\d+/) != nil && fraction.wholeMatch(of: /\d+/) != nil
            && target == whole + "." + fraction + unit
    }

    private static func preceding(_ words: [String], at i: Int) -> String? {
        guard i > 0, words[i - 1].allSatisfy(\.isLetter) else { return nil }
        let word = words[i - 1].lowercased()
        return word.count >= 3 && !Labeller.functionWords.contains(word) ? word : nil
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

    private func matches(in text: String, includeOverlaps: Bool = false) -> [(range: Range<String.Index>, key: String)] {
        guard !byPhrase.isEmpty else { return [] }
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let words = tokens.map(String.init)
        var hits: [(Range<String.Index>, String)] = [], next = 0
        for i in words.indices where i >= next {
            guard let width = starts[Self.bare(words[i]).lowercased()] else { continue }
            // Resolve overlaps longest first against the original text. Never feed replacements back into the matcher.
            for end in stride(from: min(i + width, words.count), through: i + 1, by: -1) {
                let last = end - 1
                let source = text[tokens[i].startIndex..<tokens[last].endIndex]
                guard !source.contains(where: \.isNewline) else { continue }
                let phrase = Self.bare(words[i..<end].joined(separator: " "))
                let key = phrase.lowercased()
                guard let rule = byPhrase[key] else { continue }
                if i > 0, key.hasPrefix("point "), Labeller.folded(words[i - 1]).wholeMatch(of: /\d+/) != nil { continue }
                let after = Self.cue(words, at: last).map(rule.cues.contains) == true
                let before = Self.preceding(words, at: i).map(rule.preceding.contains) == true
                let compared = words.indices.contains(end + 1) && !words[last].contains(where: { ".;:!?".contains($0) })
                    && Self.comparisons.contains(words[end].lowercased()) && words[end + 1].first?.isUppercase == true
                    && rule.peers.contains(Self.name(words[end + 1]))
                guard rule.formatting || before || after || compared,
                      let start = source.firstIndex(where: { $0.isLetter || $0.isNumber }),
                      let stop = source.lastIndex(where: { $0.isLetter || $0.isNumber }) else { continue }
                hits.append((start..<text.index(after: stop), key))
                if includeOverlaps { continue }
                next = end
                break
            }
        }
        return hits
    }

    public func applying(to text: String, paused: Set<String> = []) -> String {
        var result = text
        for hit in matches(in: text).reversed() {
            guard let rule = byPhrase[hit.key], !paused.contains(rule.id) else { continue }
            result.replaceSubrange(hit.range, with: rule.word)
        }
        return result
    }
}
