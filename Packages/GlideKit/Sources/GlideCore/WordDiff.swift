import Foundation

/// Word-level edit distance (substitutions, insertions, deletions).
public func wordEditDistance(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for (i, word) in a.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for j in b.indices {
            let above = row[j + 1]
            row[j + 1] = word == b[j] ? diagonal : 1 + min(diagonal, above, row[j])
            diagonal = above
        }
    }
    return row[b.count]
}

/// The stretches of a text of `count` words worth showing around `changes`: `margin` words either side, joined where they meet.
public func excerpts(around changes: [Range<Int>], of count: Int, margin: Int = 9) -> [Range<Int>] {
    changes.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { shown, change in
        let next = max(0, change.lowerBound - margin)..<min(count, change.upperBound + margin)
        // A gap of a few words takes less room than the dots that would stand for it.
        if let last = shown.last, next.lowerBound <= last.upperBound + 3 {
            shown[shown.count - 1] = last.lowerBound..<max(last.upperBound, next.upperBound)
        } else {
            shown.append(next.lowerBound <= 3 ? 0..<next.upperBound : next)
        }
    }.map { count - $0.upperBound <= 3 ? $0.lowerBound..<count : $0 }
}

/// Lowercased words with punctuation stripped, for scoring.
public func normalizedWords(_ text: String) -> [String] {
    text.lowercased()
        .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
        .filter { !$0.isEmpty }
}
