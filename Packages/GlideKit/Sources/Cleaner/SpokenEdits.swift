import Foundation
import GlideCore

extension Cleaner {
    private static var quoteCue: Regex<Substring> { /(?i)\bquote[ \t]+unquote\b/ }

    static func spokenEdits(_ transcript: String, spokenQuotes: Bool) -> String {
        let text = spokenQuotes && transcript.contains(quoteCue) ? formattingQuotes(transcript) : transcript
        return resolvingRestarts(text, formattedQuotes: text != transcript)
    }

    private static func formattingQuotes(_ text: String) -> String {
        // A leading "quote unquote" has no closing cue. Only take a short, complete phrase.
        let command = /(?i)\bquote[ \t]+unquote[ \t]+([\p{L}\p{N}'’-]+(?:[ \t]+[\p{L}\p{N}'’-]+){0,3})(?=[.!?](?:\s|$)|$)/
        var result = text
        for match in text.matches(of: command).reversed() {
            let before = text[..<match.range.lowerBound]
            guard !before.suffix(60).contains(/(?i)\b(?:say|says|said|saying|write|type|words?|phrase|term|literal|means?|does|of)\s+$/),
                  !match.1.contains(/(?i)\b(?:means?|literally|and|but|because|then|when|if|that|is|was|are|I|you|we|they)\b/),
                  !insideQuote(before) else { continue }
            result.replaceSubrange(match.range, with: "“\(match.1)”")
        }
        return result
    }

    private static func insideQuote(_ prefix: Substring) -> Bool {
        prefix.count(where: { "“”\"".contains($0) }) % 2 == 1
    }

    /// Only discard a single withdrawn word when the speaker repeats the lead-in to replace it.
    private static func resolvingRestarts(_ text: String, formattedQuotes: Bool) -> String {
        guard text.localizedCaseInsensitiveContains("sorry") else { return text }
        let words = text.split(whereSeparator: \.isWhitespace)
        var result = text, limit = words.count
        for i in words.indices.reversed() where i >= 3 && i + 4 < limit {
            let cue = words[i].lowercased()
            let old = words[i - 1]
            guard ["sorry", "sorry,"].contains(words[i + 1].lowercased()),
                  (["or", "or,"].contains(cue) && (old.last == "." || old.last == ","))
                    || (["oh", "oh,"].contains(cue) && old.last == ","),
                  old.count > 1, old.dropLast().allSatisfy(\.isLetter),
                  !["no", "not", "never", "nothing", "none", "neither", "without"].contains(old.dropLast().lowercased()),
                  !insideQuote(text[..<old.startIndex]) else { continue }
            for count in stride(from: min(6, i - 1, limit - i - 3), through: 2, by: -1) {
                let first = words[(i - 1 - count)..<(i - 1)]
                let second = words[(i + 2)..<(i + 2 + count)]
                let replacement = words[i + 2 + count]
                guard first.allSatisfy({ $0.allSatisfy(\.isLetter) }),
                      first.elementsEqual(second, by: { $0.lowercased() == $1.lowercased() }),
                      replacement.first?.isLetter == true,
                      replacement.prefix(while: \.isLetter).lowercased() != old.dropLast().lowercased(),
                      !text[words[first.startIndex].startIndex..<replacement.startIndex].contains(where: \.isNewline) else { continue }
                // Join a quoted description only when it immediately follows this replacement.
                if formattedQuotes, let stop = text[replacement.startIndex...].prefixMatch(of: /(?i)^(?:the|an?) +\p{L}+(\.) +“/) {
                    result.removeSubrange(stop.1.startIndex..<stop.1.endIndex)
                }
                result.removeSubrange(old.startIndex..<replacement.startIndex)
                limit = i - 1 - count
                break
            }
        }
        return result
    }

    /// Changing a restart can make Tern skip a later clause. Keep the prepared wording if it does.
    static func checkedEdits(_ output: String, prepared: String, original: String) -> String {
        if prepared.contains(quoteCue) && prepared.matches(of: quoteCue).count > output.matches(of: quoteCue).count {
            return removingHesitations(prepared)
        }
        guard prepared != original else { return output }
        let safe = removingHesitations(prepared)
        guard normalizedWords(safe) == normalizedWords(output) else { return safe }
        for phrase in safe.matches(of: /“([^”]+)”/) {
            guard output.contains(phrase.0) || output.contains("\"\(phrase.1)\"") else { return safe }
        }
        return output
    }
}
