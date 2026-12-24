import Foundation

/// Hold corrections and presumed-good dictations to separate standards. A gain on one recording
/// must never pay for breaking an untouched one.
public struct Validation: Codable, Sendable {
    public private(set) var corrected = 0, untouched = 0, regressions = 0
    public private(set) var before = 0, after = 0
    public private(set) var speech: SpeechDiagnostics?
    public var improved: Bool {
        if let speech, untouched == 0 || speech.collateral > 0 { return false }
        return corrected > 0 && after < before && regressions == 0
    }

    public init() {}

    public init(trainingIDs: [UUID]) { speech = SpeechDiagnostics(trainingIDs: trainingIDs) }

    public mutating func score(_ pair: SpeechPair, before original: String, after candidate: String) {
        if speech == nil { speech = SpeechDiagnostics(trainingIDs: []) }
        let base = pair.errors(in: original), next = pair.errors(in: candidate)
        speech?.tested.append(pair.id)
        if base.words == next.words && original != candidate { speech?.formatting += 1 }
        if pair.corrected {
            score(corrected: true, before: base.missed, after: next.missed)
            if next.regresses(from: base) {
                speech?.collateral += 1
                speech?.regressed.append(pair.id)
            }
        } else {
            untouched += 1
            if next.regresses(from: base) {
                regressions += 1
                speech?.regressed.append(pair.id)
            }
        }
    }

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

/// Local replay identifiers only. Speech fitting consumes the recordings in order without random sampling.
public struct SpeechDiagnostics: Codable, Sendable {
    public let trainingIDs: [UUID]
    public var tested: [UUID] = []
    public var regressed: [UUID] = []
    public var formatting = 0
    public var collateral = 0
}

/// A speech reference is verbatim, including hesitations. Only the mishearings change.
public struct SpeechPair: Sendable {
    /// Homophones such as “turn” and “Tern” need a nearby matching word as well as matching audio.
    public struct Context: Sendable, Hashable, Codable {
        public let before: String?
        public let after: String?

        public init(before: String?, after: String?) {
            (self.before, self.after) = (before, after)
        }
    }

    public struct Fix: Sendable, Hashable {
        public let heard: [String]
        public let word: String
        public let reviewed: Bool

        /// Indices in the normalized verbatim reference, after applying only eligible corrections.
        public let range: Range<Int>

        public let context: Context?

        public init(heard: [String], word: String, reviewed: Bool, range: Range<Int>, context: Context? = nil) {
            (self.heard, self.word, self.reviewed, self.range, self.context) = (heard, word, reviewed, range, context)
        }
    }

    public let id: UUID
    public let target: String
    public let fixes: [Fix]
    public let heldOut: Bool
    public var corrected: Bool { !fixes.isEmpty }

    public init(id: UUID, target: String, fixes: [Fix], heldOut: Bool) {
        (self.id, self.target, self.fixes, self.heldOut) = (id, target, fixes, heldOut || fixes.isEmpty)
    }
}

extension SpeechPair {
    public struct Errors: Sendable {
        public let missed: Int
        public let total: Int
        fileprivate let words: [String]
        private let missing: Set<Int>

        fileprivate init(reference: [String], words: [String], fixes: [Fix]) {
            self.words = words
            total = wordEditDistance(reference, words)
            // Align by position so saying the same word elsewhere cannot silently fix a different occurrence.
            missing = Set(reference.difference(from: words).insertions.compactMap { change -> Int? in
                if case let .insert(offset, _, _) = change { return offset }
                return nil
            })
            missed = missing.count { i in fixes.contains { $0.range.contains(i) } }
        }

        public func regresses(from base: Self) -> Bool {
            total > base.total || !missing.isSubset(of: base.missing)
        }
    }

    public func errors(in text: String) -> Errors {
        Errors(reference: normalizedWords(target), words: normalizedWords(text), fixes: fixes)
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
