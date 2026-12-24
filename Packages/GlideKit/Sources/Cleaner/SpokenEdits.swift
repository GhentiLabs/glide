import Foundation
import GlideCore

extension Cleaner {
    private static var quoteCue: Regex<Substring> { /(?i)\bquote[ \t]+unquote\b/ }

    static func spokenEdits(_ text: String, spokenQuotes: Bool) -> String {
        guard spokenQuotes, text.contains(quoteCue) else { return text }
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

    /// Formatting a spoken quote must not let cleanup skip a later clause.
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
