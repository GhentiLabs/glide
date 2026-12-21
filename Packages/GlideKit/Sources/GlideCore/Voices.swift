import Foundation

/// A person Glide knows by voice: voiceprints from recordings where the user named them. Kept on this Mac only and never synced.
public struct Voice: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    public var name: String
    /// Newest last. Each is one speaker's voiceprint from one recording.
    public var prints: [[Float]]

    public init(id: UUID = UUID(), name: String, prints: [[Float]]) { (self.id, self.name, self.prints) = (id, name, prints) }
}

public enum Voices {
    /// How far apart two voiceprints can be and still be taken as one person. In meetings from the AMI corpus one person in
    /// two recordings measured 0.02 to 0.17 apart, the far end with a headset in one and a microphone across the room in
    /// the other, and two different people 0.55 and up (`glide-bench speakers`). A voice in between stays unnamed.
    public static let threshold: Float = 0.35

    /// 0 for the same direction, 1 for unrelated, 2 for opposite or unusable.
    public static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 2 }
        var dot: Float = 0, aa: Float = 0, bb: Float = 0
        for i in a.indices { (dot, aa, bb) = (dot + a[i] * b[i], aa + a[i] * a[i], bb + b[i] * b[i]) }
        return aa > 0 && bb > 0 ? 1 - dot / (aa * bb).squareRoot() : 2
    }

    /// The known voice for each voiceprint, or nil for a stranger. A voice is as near as its nearest print, the closest
    /// pairs are settled first, and one voice names one speaker at most, so two similar people never both get one name.
    public static func match(_ prints: [[Float]], in voices: [Voice], within threshold: Float = threshold) -> [Voice?] {
        var pairs: [(speaker: Int, voice: Int, distance: Float)] = []
        for (s, print) in prints.enumerated() {
            for (v, voice) in voices.enumerated() {
                if let nearest = voice.prints.map({ distance(print, $0) }).min(), nearest < threshold { pairs.append((s, v, nearest)) }
            }
        }
        var found = [Voice?](repeating: nil, count: prints.count), used = Set<Int>()
        for pair in pairs.sorted(by: { $0.distance < $1.distance }) where found[pair.speaker] == nil && !used.contains(pair.voice) {
            found[pair.speaker] = voices[pair.voice]
            used.insert(pair.voice)
        }
        return found
    }
}
