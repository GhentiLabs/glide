import Foundation

/// A recorded call, a meeting in a room, or a file or video brought in: who said what, and when. Kept on this Mac only
/// and never synced.
public struct Meeting: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    public let start: Date
    /// The call app it was recorded in, as the user knows it, such as Zoom.
    public var app: String
    /// What a meeting in a room, a file or a video is called. Nil for a call, which is named after its app and is the
    /// only kind with two tracks.
    public var title: String?
    public var duration: TimeInterval = 0
    /// A call with no intelligible remote track is split like a room, without assuming the mic is one person.
    public var microphoneOnly: Bool?
    public var hasOwnTrack: Bool { title == nil && microphoneOnly != true }
    /// Display names by speaker number. In a call 0 is the user, from the microphone; every other speaker comes from
    /// splitting a track by voice.
    public var speakers: [String] = ["You"]
    /// A voiceprint per speaker, empty where there is none. Nil in meetings from before voices were kept.
    public var prints: [[Float]]?
    /// How many people spoke, once the user has said; nil leaves the count to the diarizer.
    public var speakerCount: Int?
    public var lines: [Line] = []
    /// Nil until the recording has been transcribed.
    public var transcribed: Date?

    public struct Line: Codable, Sendable, Hashable {
        public var speaker: Int
        /// Seconds from the start of the recording.
        public let start: TimeInterval
        /// Nil in meetings from before line ends were kept.
        public var end: TimeInterval?
        public let text: String
    }

    /// A transcribed word from a track, in seconds from the start of the recording.
    public struct Word: Sendable, Equatable {
        public let text: String
        public let start: TimeInterval
        public let end: TimeInterval
        public init(_ text: String, _ start: TimeInterval, _ end: TimeInterval) { (self.text, self.start, self.end) = (text, start, end) }
    }

    /// A stretch of a track one voice speaks, as the diarizer labels it, or under one name, as Zoom shows it.
    public struct Turn: Codable, Sendable, Equatable {
        public let speaker: String
        public let start: TimeInterval
        public let end: TimeInterval
        public init(_ speaker: String, _ start: TimeInterval, _ end: TimeInterval) { (self.speaker, self.start, self.end) = (speaker, start, end) }
    }

    public init(id: UUID = UUID(), start: Date = .now, app: String, title: String? = nil) {
        (self.id, self.start, self.app, self.title) = (id, start, app, title)
        if title != nil { speakers = [] }
    }

    public var name: String { title ?? "\(app) call" }

    /// The label a speaker has until someone names them.
    public static func unnamed(_ name: String) -> Bool { name.hasPrefix("Speaker ") && Int(name.dropFirst(8)) != nil }

    /// Fills `speakers`, `prints` and `lines` from the user's words, the other track's words, and that track's turns and
    /// voiceprints by turn label. `you` nil is a single track with no speaker known beforehand. A word goes to the turn
    /// it overlaps most, or the nearest one; voices are numbered in the order they first speak, and their labels returned so.
    @discardableResult
    public mutating func transcript(you: [Word]?, call: [Word], turns: [Turn], prints: [String: [Float]] = [:]) -> [String] {
        let you = you.map { Self.withoutEcho($0, of: call) }
        let first = you == nil ? 0 : 1
        var numbers: [String: Int] = [:]
        let called = call.map { word -> (Int, Word) in
            let overlap = { (t: Turn) in min(t.end, word.end) - max(t.start, word.start) }
            let distance = { (t: Turn) in max(t.start - word.end, word.start - t.end, 0) }
            let turn = turns.max { (overlap($0), -distance($0)) < (overlap($1), -distance($1)) }
            let label = turn?.speaker ?? ""
            if numbers[label] == nil { numbers[label] = numbers.count + first }
            return (numbers[label]!, word)
        }
        let labels = numbers.sorted { $0.value < $1.value }.map(\.key)
        speakers = (you == nil ? [] : ["You"]) + labels.indices.map { "Speaker \($0 + 1)" }
        self.prints = (you == nil ? [] : [[]]) + labels.map { prints[$0] ?? [] }
        lines = []
        var text: [String] = [], speaker = -1, start: TimeInterval = 0, end: TimeInterval = 0
        func flush() { if !text.isEmpty { lines.append(Line(speaker: speaker, start: start, end: end, text: text.joined(separator: " "))) } }
        for (who, word) in ((you ?? []).map { (0, $0) } + called).sorted(by: { $0.1.start < $1.1.start }) {
            // Give long monologues readable, independently correctable turns.
            let sentenceEnd = text.last?.last.map { ".?!".contains($0) } == true
            if who != speaker || word.start - end > 2 || text.count >= 60 || (sentenceEnd && text.count >= 18) {
                flush()
                (text, speaker, start) = ([], who, word.start)
            }
            text.append(word.text)
            end = word.end
        }
        flush()
        return labels
    }

    /// The transcript of a call still going on. Voices are only told apart at the end, so names come from who Zoom shows
    /// `talking`, and everyone it doesn't name is one speaker.
    public mutating func liveTranscript(you: [Word], call: [Word], talking: [Turn]) {
        // Readings are a second apart, so a word right beside someone's turn is theirs before it's nobody's.
        let turns = talking.compactMap { turn in
            !turn.speaker.isEmpty ? turn : turn.end - turn.start > 2 ? Turn("", turn.start + 1, turn.end - 1) : nil
        }
        speakers = ["You"] + transcript(you: you, call: call, turns: turns).map { $0.isEmpty ? "Others" : $0 }
    }

    /// The user's words without the call's, which the microphone also hears when they play from the speakers. A stretch goes
    /// when it says what the call says at that moment, or the same four words in a row within three seconds, as the two tracks
    /// can drift apart on a busy Mac. Echo is transcribed less well, so up to two other words within it, or at either end, go
    /// too if the call was speaking then.
    /// shortcut: works on words, so what the user says over the call can come out garbled; cancel the echo in the audio if that matters.
    static func withoutEcho(_ you: [Word], of call: [Word]) -> [Word] {
        let key = { (word: Word) in word.text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let said = Dictionary(grouping: call, by: key).mapValues { $0.map(\.start) }
        let phrases = { (words: [Word]) in
            words.indices.dropLast(3).map { (text: words[$0..<$0 + 4].map(key).joined(separator: " "), start: words[$0].start) }
        }
        let saidPhrases = Dictionary(grouping: phrases(call), by: \.text).mapValues { $0.map(\.start) }
        var nearest = 0
        var heard = you.map { word -> (echo: Bool, during: Bool) in
            while nearest < call.count, call[nearest].end < word.start - 0.4 { nearest += 1 }
            return (said[key(word)]?.contains { abs($0 - word.start) < 0.8 } == true, nearest < call.count && call[nearest].start < word.end + 0.4)
        }
        for (i, phrase) in phrases(you).enumerated() where saidPhrases[phrase.text]?.contains(where: { abs($0 - phrase.start) < 3 }) == true {
            for j in i..<i + 4 { heard[j].echo = true }
        }
        var kept: [Word] = [], i = 0
        while i < you.count {
            // An utterance: words with no pause between them.
            var end = i + 1
            while end < you.count, you[end].start - you[end - 1].end < 0.6 { end += 1 }
            // Within it, echo with short gaps filled in.
            var echo = (i..<end).map { heard[$0].echo }, at = 0
            while at < echo.count {
                let stop = echo[at...].firstIndex(of: true) ?? echo.count
                if stop > at, stop - at <= 2, echo.contains(true), (at..<stop).allSatisfy({ heard[i + $0].during }) {
                    for j in at..<stop { echo[j] = true }
                }
                at = stop
                while at < echo.count, echo[at] { at += 1 }
            }
            // A word or two in common is chance, unless that's all that was said.
            var from = 0
            while from < echo.count {
                let to = echo[from...].firstIndex { $0 != echo[from] } ?? echo.count
                let matches = (from..<to).count { heard[i + $0].echo }
                if !echo[from] || (matches < 3 && matches < echo.count) { kept += you[(i + from)..<(i + to)] }
                from = to
            }
            i = end
        }
        return kept
    }

    /// A name for each voice in a call that Zoom showed `talking` for at least three quarters of what it said.
    ///
    /// Zoom's mark takes a second to move, so a short remark can fall under whoever spoke before. When two voices earn one
    /// name, it goes to the one with more of it. The other gets it too, as the same person split in two, only for a line long
    /// enough to have been marked itself, and not once the user has said how many people there are.
    public func names(from talking: [Turn]) -> [Int: String] {
        guard hasOwnTrack else { return [:] }
        var shown: [Int: [String: (all: TimeInterval, long: TimeInterval)]] = [:]
        for line in lines where line.speaker != 0 {
            let end = line.end ?? line.start
            for turn in talking where !turn.speaker.isEmpty && turn.start < end && turn.end > line.start {
                let shared = min(turn.end, end) - max(turn.start, line.start)
                shown[line.speaker, default: [:]][turn.speaker, default: (0, 0)].all += shared
                if end - line.start >= 2 { shown[line.speaker]![turn.speaker]!.long += shared }
            }
        }
        let best = shown.compactMapValues { names in
            names.first { $0.value.all >= max(0.5, names.values.reduce(0) { $0 + $1.all } * 0.75) }
        }
        return best.filter { speaker, name in
            let most = best.values.filter { $0.key == name.key }.map(\.value.all).max()
            return name.value.all == most || (speakerCount == nil && name.value.long >= 2)
        }.mapValues(\.key)
    }

    /// Names a speaker. A name another speaker here already has makes the two one person.
    public mutating func name(_ speaker: Int, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, speakers.indices.contains(speaker), !isYou(speaker) else { return }
        if let other = speakers.indices.first(where: { $0 != speaker && speakers[$0].caseInsensitiveCompare(name) == .orderedSame }) {
            for i in lines.indices where lines[i].speaker == speaker { lines[i].speaker = other }
            remove(speaker)
        } else {
            speakers[speaker] = name
        }
    }

    /// Gives one line to another speaker. A speaker left with no lines goes.
    public mutating func move(line: Int, to speaker: Int) {
        guard lines.indices.contains(line), speakers.indices.contains(speaker) else { return }
        let old = lines[line].speaker
        lines[line].speaker = speaker
        if !isYou(old), !lines.contains(where: { $0.speaker == old }) { remove(old) }
    }

    /// The user's own microphone in a call, which keeps its place whatever is said.
    private func isYou(_ speaker: Int) -> Bool { speaker == 0 && hasOwnTrack }

    private mutating func remove(_ speaker: Int) {
        speakers.remove(at: speaker)
        if prints?.indices.contains(speaker) == true { prints?.remove(at: speaker) }
        for i in lines.indices where lines[i].speaker > speaker { lines[i].speaker -= 1 }
    }

    /// The whole transcript as plain text, one line per turn.
    public var plainText: String {
        lines.map { "\(speakers.indices.contains($0.speaker) ? speakers[$0.speaker] : "Speaker \($0.speaker)"): \($0.text)" }
            .joined(separator: "\n")
    }

    /// A text file for each transcribed meeting, for exporting them all to one folder. Names start with the day, are
    /// safe as file names, and differ even where the disk ignores case.
    public static func files(_ meetings: [Meeting], timeZone: TimeZone = .current) -> [(name: String, text: String)] {
        var taken = Set<String>()
        return meetings.filter { $0.transcribed != nil }.map { meeting in
            let day = meeting.start.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
            let base = String("\(day) \(meeting.name.prefix(120))".map { "/:".contains($0) || $0.isNewline ? "-" : $0 })
            var name = base, copy = 1
            while !taken.insert(name.lowercased()).inserted { (copy, name) = (copy + 1, "\(base) \(copy + 1)") }
            let when = meeting.start.formatted(Date.FormatStyle(date: .long, time: .shortened, timeZone: timeZone))
            return ("\(name).txt", "\(meeting.name)\n\(when)\n\n\(meeting.plainText)\n")
        }
    }
}
