import Foundation
import GlideCore

/// The Training page and Train Now use the same eligibility checks.
public struct TrainingPlan: Sendable {
    public let speech: [SpeechPair]
    public var corrections: Int { speech.count(where: \.corrected) }
    public var controls: Int { speech.count(where: { !$0.corrected }) }
    public var eligible: Bool {
        corrections >= Labeller.minimumSpeechCorrections && controls > 0
            && speech.contains { $0.heldOut && $0.corrected } && speech.contains { !$0.heldOut && $0.corrected }
    }

    public init(speech: [SpeechPair]) { self.speech = speech }
}

extension Labeller {
    public static let minimumSpeechCorrections = 5

    /// One transcript in four judges training rather than teaching it. Decided by the text, so a dictation stays on the same
    /// side on every run (a kept add-on is never judged on what it trained on) and repeats of one sentence never straddle.
    static func isHeldOut(_ transcript: String) -> Bool { stableHash(transcript) % 4 == 0 }

    /// Tells a correction from the ones an earlier run already learned from. Fixing the same dictation again makes a new one, and so
    /// does a new base `model`, which starts without anything learned.
    public static func fingerprint(_ id: UUID, target: String, model: String) -> UInt64 { stableHash(id.uuidString + target + model) }

    /// FNV-1a: Swift's own hash is seeded per launch.
    static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
}
