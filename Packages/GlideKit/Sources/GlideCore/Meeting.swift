import Foundation

/// A recorded call: who said what, and when. Kept on this Mac only and never synced.
public struct Meeting: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    public let start: Date
    /// The call app it was recorded in, as the user knows it, such as Zoom.
    public var app: String
    public var duration: TimeInterval = 0
    /// Display names by speaker number. 0 is the user, from the microphone; the rest come from the call's audio.
    public var speakers: [String] = ["You"]
    public var lines: [Line] = []
    /// Nil until the recording has been transcribed.
    public var transcribed: Date?

    public struct Line: Codable, Sendable, Hashable {
        public let speaker: Int
        /// Seconds from the start of the recording.
        public let start: TimeInterval
        public let text: String
    }

    /// A transcribed word from one of the two tracks, in seconds from the start of the recording.
    public struct Word: Sendable, Equatable {
        public let text: String
        public let start: TimeInterval
        public let end: TimeInterval
        public init(_ text: String, _ start: TimeInterval, _ end: TimeInterval) { (self.text, self.start, self.end) = (text, start, end) }
    }

    /// A stretch of the call's audio one voice speaks, as the diarizer labels it.
    public struct Turn: Sendable, Equatable {
        public let speaker: String
        public let start: TimeInterval
        public let end: TimeInterval
        public init(_ speaker: String, _ start: TimeInterval, _ end: TimeInterval) { (self.speaker, self.start, self.end) = (speaker, start, end) }
    }

    public init(id: UUID = UUID(), start: Date = .now, app: String) { (self.id, self.start, self.app) = (id, start, app) }

    /// Fills `speakers` and `lines` from the user's words, the call's words and the call's turns. A call word goes to the
    /// turn it overlaps most, or the nearest one; voices are numbered in the order they first speak.
    public mutating func transcript(you: [Word], call: [Word], turns: [Turn]) {
        var numbers: [String: Int] = [:]
        let called = call.map { word -> (Int, Word) in
            let overlap = { (t: Turn) in min(t.end, word.end) - max(t.start, word.start) }
            let distance = { (t: Turn) in max(t.start - word.end, word.start - t.end, 0) }
            let turn = turns.max { (overlap($0), -distance($0)) < (overlap($1), -distance($1)) }
            let label = turn?.speaker ?? ""
            if numbers[label] == nil { numbers[label] = numbers.count + 1 }
            return (numbers[label]!, word)
        }
        speakers = ["You"] + (0..<numbers.count).map { "Speaker \($0 + 1)" }
        lines = []
        var text: [String] = [], speaker = -1, start: TimeInterval = 0, end: TimeInterval = 0
        func flush() { if !text.isEmpty { lines.append(Line(speaker: speaker, start: start, text: text.joined(separator: " "))) } }
        for (who, word) in (you.map { (0, $0) } + called).sorted(by: { $0.1.start < $1.1.start }) {
            // A long pause starts a new line even when the same person keeps talking.
            if who != speaker || word.start - end > 2 {
                flush()
                (text, speaker, start) = ([], who, word.start)
            }
            text.append(word.text)
            end = word.end
        }
        flush()
    }

    /// The whole transcript as plain text, one line per turn.
    public var plainText: String {
        lines.map { "\(speakers.indices.contains($0.speaker) ? speakers[$0.speaker] : "Speaker \($0.speaker)"): \($0.text)" }
            .joined(separator: "\n")
    }
}
