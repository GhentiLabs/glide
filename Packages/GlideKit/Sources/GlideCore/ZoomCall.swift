import Foundation

/// Who Zoom shows talking during a call, from the labels its windows give screen readers, read every second or so.
///
/// Each person has a tile: "Ana Ruiz, Computer audio unmuted, Video off". With three or more people, the tile of whoever is
/// talking also ends in "active speaker". With two, Zoom marks nobody, but only the other person can be talking. While a screen
/// is shared, a small window says "Talking: Ana Ruiz" instead.
/// shortcut: knows Zoom's English labels only; add the words of another language when someone uses Zoom in it.
public struct ZoomCall: Sendable {
    /// The call so far in stretches, each with the name Zoom showed, or "" when it showed none that can be trusted.
    public private(set) var turns: [Meeting.Turn] = []
    /// The user's own names, in lower case. Zoom marks them too, and they aren't on the call's track.
    private var me: Set<String>

    /// How long someone has been talking before Zoom marks them, in seconds.
    static let lag = 1.2
    /// A longer time without a reading is a gap that nothing is known about.
    static let gap = 3.0

    public init(me: String = NSFullUserName()) { self.me = [me.lowercased()] }

    /// Takes in what Zoom's windows say at `time`, in seconds from the start of the recording. `complete` is whether that is
    /// all they say.
    public mutating func read(_ labels: [String], complete: Bool, at time: TimeInterval) {
        let name = talking(labels, complete: complete) ?? ""
        let end = time - Self.lag, last = turns.last?.end ?? 0
        guard end > last else { return }
        if let turn = turns.last, turn.speaker == name, end - last < Self.gap {
            turns[turns.count - 1] = Meeting.Turn(name, turn.start, end)
        } else {
            turns.append(Meeting.Turn(name, max(last, end - Self.gap), end))
        }
    }

    private mutating func talking(_ labels: [String], complete: Bool) -> String? {
        var tiles: [String: (muted: Bool, held: Bool)] = [:]
        var marked = Set<String>(), people: Int?
        for label in labels {
            if let own = label.wholeMatch(of: /(.+?) \((?:[^()]*, )?me\)/), let name = Self.name(own.1) {
                me.insert(name.lowercased())
            } else if label.hasPrefix("Talking: "), let name = Self.name(label.dropFirst(9)) {
                marked.insert(name)
            } else if let tile = label.wholeMatch(of: /(.+?), (?:(?:Computer audio|Telephone) (un)?muted|No audio connected)\b(.*)/), let name = Self.name(tile.1) {
                let states = tile.3.lowercased()
                tiles[name] = (tile.2 == nil, states.contains(", pinned") || states.contains(", spotlighted"))
                if states.contains(", active speaker") { marked.insert(name) }
            } else if let count = label.firstMatch(of: /(\d+) participants?$|^Participants \((\d+)\)$/) {
                people = (count.1 ?? count.2).flatMap { Int($0) }
            }
        }
        if !marked.isEmpty { return marked.count == 1 && !me.contains(marked.first!.lowercased()) ? marked.first : nil }
        // Nobody is marked, so it's whoever is left once the user and the muted are ruled out, if everyone can be seen.
        let others = tiles.filter { !me.contains($0.key.lowercased()) }, able = others.filter { !$0.value.muted }
        guard complete, able.count == 1, let one = able.first,
              people == others.count + 1 || (others.count == 1 && !one.value.held) else { return nil }
        return one.key
    }

    /// The name alone, without the notes Zoom puts after it, such as (Host) or (she/her).
    private static func name(_ label: Substring) -> String? {
        var name = label.trimmingCharacters(in: .whitespaces)
        while let note = name.firstMatch(of: /\ \(([^()]*)\)$/),
              note.1.contains("/") || note.1.lowercased().split(separator: ", ").allSatisfy({ ["host", "co-host", "guest", "me"].contains($0) }) {
            name.removeSubrange(note.range)
        }
        // "You" and "Speaker 2" are what Glide calls people itself.
        return name.isEmpty || name.count > 80 || name.contains(where: \.isNewline) || name.lowercased() == "you" || Meeting.unnamed(name) ? nil : name
    }
}
