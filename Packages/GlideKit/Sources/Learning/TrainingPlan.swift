import Foundation
import GlideCore

/// The Training page and both launch paths use the same eligibility checks.
public struct TrainingPlan: Sendable {
    public let speech: [SpeechPair]
    public let cleanup: [CleanupPair]

    public init(speech: [SpeechPair], cleanup: [CleanupPair]) {
        self.speech = speech.contains { $0.heldOut && !$0.corrected } ? speech : []
        self.cleanup = cleanup.contains { $0.heldOut && !$0.corrected } ? cleanup : []
    }

    public static func ready(_ corrections: [String], previous: [String], last: Date?, minimumNew: Int, automatic: Bool) -> Bool {
        guard !corrections.isEmpty else { return false }
        if !automatic { return true }
        return Set(corrections).subtracting(previous).count >= minimumNew
            && Date.now.timeIntervalSince(last ?? .distantPast) >= 3 * 86400
    }
}
