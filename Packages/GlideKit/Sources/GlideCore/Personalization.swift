import Foundation

/// Hold corrections and presumed-good dictations to separate standards. A gain on one recording
/// must never pay for breaking an untouched one.
public struct Validation: Codable, Sendable {
    public private(set) var corrected = 0, untouched = 0, regressions = 0
    public private(set) var before = 0, after = 0
    public var improved: Bool { corrected > 0 && after < before && regressions == 0 }

    public init() {}

    public mutating func score(corrected: Bool, before: Int, after: Int) {
        if corrected {
            self.corrected += 1
            self.before += before
            self.after += after
        } else {
            untouched += 1
            if after > before { regressions += 1 }
        }
    }
}

/// A speech reference is verbatim, including hesitations. Only the mishearings change.
public struct SpeechPair: Sendable {
    public struct Fix: Sendable, Hashable {
        public let heard: [String]
        public let word: String
        public let reviewed: Bool

        public init(heard: [String], word: String, reviewed: Bool) {
            (self.heard, self.word, self.reviewed) = (heard, word, reviewed)
        }
    }

    public let id: UUID
    public let target: String
    public let fixes: [Fix]
    public let heldOut: Bool
    public var corrected: Bool { !fixes.isEmpty }

    public init(id: UUID, target: String, fixes: [Fix], heldOut: Bool) {
        (self.id, self.target, self.fixes, self.heldOut) = (id, target, fixes, heldOut)
    }
}

public enum WritingStyle: String, CaseIterable, Codable, Sendable {
    case natural, formal, casual
}
