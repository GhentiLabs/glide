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

/// A transcript and the text the user kept for it.
public struct CleanupPair: Sendable {
    public let input: String
    public let target: String
    /// The dictation it came from, so a pair training can't learn can be shown to the user.
    public let id: UUID
    /// Judges the add-on instead of teaching it.
    public let heldOut: Bool
    public let corrected: Bool
    public init(input: String, target: String, id: UUID = UUID(), heldOut: Bool = false, corrected: Bool = true) {
        self.corrected = corrected
        (self.input, self.target, self.id, self.heldOut) = (input, target, id, heldOut)
    }
}

/// Word edits from the model's output to the kept text, summed over the held-out pairs.
public struct TrainingReport: Sendable, Codable {
    public let trained: Int
    public let heldOut: Int
    public let before: Int
    public let after: Int
    /// Mean training loss of each epoch. Falling means it is learning your examples.
    public let epochLosses: [Float]
    /// Loss on the held-out pairs with the base model and with the new add-on. Falling means what it learned carries over
    /// to dictations it never saw; it moves before the edit counts do.
    public let heldOutLossBefore: Float
    public let heldOutLossAfter: Float
    /// Training pairs whose loss stayed high while the rest fell: likely mistakes, or fixes that disagree with the rest.
    public let hardToLearn: [UUID]
    public var broken: Int?
    public var validation: Validation?
    public init(trained: Int, validation: Validation, epochLosses: [Float] = [], heldOutLossBefore: Float = 0,
                heldOutLossAfter: Float = 0, hardToLearn: [UUID] = [], broken: Int? = nil) {
        self.trained = trained
        heldOut = validation.corrected + validation.untouched
        (before, after) = (validation.before, validation.after)
        self.validation = validation
        self.epochLosses = epochLosses
        self.heldOutLossBefore = heldOutLossBefore
        self.heldOutLossAfter = heldOutLossAfter
        self.hardToLearn = hardToLearn
        self.broken = broken
    }

    public var kept: Bool { (validation?.improved ?? (after < before)) && (broken ?? 0) == 0 }
}

/// Why a run ended without a result.
public enum TrainingStop: String, Sendable, Codable, Error {
    /// On battery or in Low Power Mode.
    case unplugged
    /// macOS wanted the Mac for something else.
    case macNeeded
    case noSpeaker
    case dataChanged
    case disabled
    case failed
}
