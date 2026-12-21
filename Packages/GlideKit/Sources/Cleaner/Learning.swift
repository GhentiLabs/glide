import Foundation
import os

/// Nightly personal tuning: a LoRA add-on trained on the user's own corrections, on this Mac only, then written into the
/// Neural Engine packages.
extension Cleaner {
    /// A transcript and the text the user kept for it.
    public struct Pair: Sendable {
        public let input: String
        public let target: String
        /// The dictation it came from, so a pair training can't learn can be shown to the user.
        public let id: UUID?
        /// Judges the add-on instead of teaching it.
        public let heldOut: Bool
        /// The user fixed this one; otherwise they left it as it was pasted.
        public let corrected: Bool
        public init(input: String, target: String, id: UUID? = nil, heldOut: Bool = false, corrected: Bool = true) {
            (self.input, self.target, self.id, self.heldOut, self.corrected) = (input, target, id, heldOut, corrected)
        }
    }

    public struct Report: Sendable, Codable {
        public let trained: Int
        public let heldOut: Int
        /// Word edits from what gets pasted to the text the user kept, summed over the held-out corrections.
        public let before: Int
        public let after: Int
        /// Held-out dictations the user left alone, and safety sentences, that the add-on made worse. Nil in runs from before 2.2.
        public let broken: Int?
        /// Mean training loss of each epoch. Falling means it is learning your examples.
        public let epochLosses: [Float]
        /// Loss on the held-out pairs with the base model and with the new add-on. Falling means what it learned carries over
        /// to dictations it never saw; it moves before the edit counts do.
        public let heldOutLossBefore: Float
        public let heldOutLossAfter: Float
        /// Training pairs whose loss stayed high while the rest fell: likely mistakes, or fixes that disagree with the rest.
        public let hardToLearn: [UUID]
        public var kept: Bool { after < before && broken ?? 0 == 0 }
    }

    /// Why a run ended without a result.
    public enum Stop: String, Sendable, Codable, Error {
        /// On battery or in Low Power Mode.
        case unplugged
        /// macOS wanted the Mac for something else.
        case macNeeded
        case failed
    }

    /// Where the tuned copy of the model is built before it replaces the current one.
    var staging: URL { directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent + ".learning") }

    /// Foundation raises an Objective-C exception if shouldDefer is read outside a scheduled activity.
    public static func stopReason(automatic: Bool, externalPower: () -> Bool, shouldDefer: () -> Bool) -> Stop? {
        guard automatic else { return nil }
        if !externalPower() { return .unplugged }
        return shouldDefer() ? .macNeeded : nil
    }

    static let epochs = 5
    /// 1e-3 and 1e-4 diverge with an add-on in every layer (training/README.md, training probe).
    static let learningRate: Float = 2e-5

    /// Trains a fresh add-on on `pairs`, always from the base model and never from the last add-on, and keeps it only if the
    /// held-out corrections need fewer fixes than now and nothing that was fine got worse. Ends early once `shouldStop` gives a reason.
    public func learn(from pairs: [Pair], shouldStop: @escaping @Sendable () -> Stop?) async -> Result<Report, Stop> {
        guard let engine, !learning else { return .failure(.failed) }
        learning = true
        defer { learning = false }
        let train = pairs.filter { !$0.heldOut }, heldOut = pairs.filter(\.heldOut)
        guard !train.isEmpty, !heldOut.isEmpty else { return .failure(.failed) }
        defer { try? FileManager.default.removeItem(at: staging) }
        let checkStop: @Sendable () throws -> Void = { if let reason = shouldStop() { throw reason } }
        do {
            let measure = { (engine: NeuralEngine) in
                (heldOut: try Self.edits(heldOut, engine, checkStop: checkStop), safety: try Self.edits(Self.safety, engine, wordsOnly: true, checkStop: checkStop))
            }
            let before = try measure(engine)
            let tokenize = { (pair: Pair) in (prompt: try engine.promptIDs(pair.input), answer: engine.tokens(pair.target + "<|im_end|>")) }
            let examples = try train.map(tokenize), heldOutExamples = try heldOut.map(tokenize)
            let epochLosses: [Float], heldOutLoss: (before: Float, after: Float), hardToLearn: [UUID]
            // In its own scope so the trainer's weights are freed before the tuned model compiles and loads.
            do {
                defer { Trainer.releaseMemory() }
                let trainer = try Trainer(directory: directory)
                let lossBefore = try trainer.loss(on: heldOutExamples, checkStop: checkStop)
                let losses = try await trainer.train(on: examples, epochs: Self.epochs, learningRate: Self.learningRate, checkStop: checkStop)
                epochLosses = losses.map { $0.reduce(0, +) / Float($0.count) }
                heldOutLoss = (lossBefore, try trainer.loss(on: heldOutExamples, checkStop: checkStop))
                // Fixes that disagree with the rest are learned last, by rote, so their loss stays high after the first epoch.
                // The first is left out: it is mostly loss from before any learning, and its order is random.
                let settled = losses.count > 1 ? Array(losses.dropFirst()) : losses
                let effort = train.indices.map { i in settled.reduce(0) { $0 + $1[i] } / Float(settled.count) }
                hardToLearn = Self.outliers(zip(train, effort).map { ($0.id, $1) })
                // A copy of the model (APFS clones it, so it costs no space until written) with the add-on in its bodies.
                try? FileManager.default.removeItem(at: staging)
                try FileManager.default.copyItem(at: directory, to: staging)
                try FileManager.default.removeItem(at: staging.appendingPathComponent("compiled"))
                try trainer.write(to: staging)
            }
            try checkStop()
            let tuned = try await NeuralEngine(directory: staging, head: engine.head)
            let after = try measure(tuned)
            let verdict = Self.judge(heldOut, before: before.heldOut, after: after.heldOut)
            let unsafe = Self.judge(Self.safety, before: before.safety, after: after.safety)
            let report = Report(trained: train.count, heldOut: heldOut.count, before: verdict.before, after: verdict.after, broken: verdict.broken + unsafe.broken,
                                epochLosses: epochLosses, heldOutLossBefore: heldOutLoss.before, heldOutLossAfter: heldOutLoss.after,
                                hardToLearn: hardToLearn)
            guard report.kept else { return .success(report) }
            // Moved, not copied, so the next launch finds what Core ML already keeps for it. If the swap fails, that launch recompiles it.
            let head = "compiled/head.mlmodelc"
            try FileManager.default.moveItem(at: directory.appendingPathComponent(head), to: staging.appendingPathComponent(head))
            _ = try FileManager.default.replaceItemAt(directory, withItemAt: staging)
            self.engine = tuned
            return .success(report)
        } catch let reason as Stop {
            return .failure(reason)
        } catch {
            Logger(subsystem: "com.ghentilabs.glide", category: "training").error("run failed: \(error.localizedDescription, privacy: .public)")
            return .failure(.failed)
        }
    }

    /// Pairs whose average training loss after the first epoch is well above the rest.
    /// shortcut: 6× the median and at least 0.3, from learning tests where a contradicting fix scored about 12× (0.6) and
    /// the hardest real one about 3× (0.17); retune once real flags have been reviewed.
    static func outliers(_ losses: [(id: UUID?, loss: Float)]) -> [UUID] {
        let sorted = losses.map(\.loss).sorted()
        guard !sorted.isEmpty else { return [] }
        let bar = max(0.3, 6 * sorted[sorted.count / 2])
        return losses.filter { $0.loss > bar }.compactMap(\.id)
    }

    /// Word edits from what gets pasted to the target, for each pair. `wordsOnly` leaves out case and punctuation, for the
    /// safety sentences: how the user likes those is theirs to teach.
    static func edits(_ pairs: [Pair], _ engine: NeuralEngine, wordsOnly: Bool = false, checkStop: () throws -> Void) throws -> [Int] {
        try pairs.map { pair in
            try checkStop()
            let pasted = clean(chunk: pair.input, engine)
            return wordsOnly ? wordEdits(plain(pasted), plain(pair.target)) : wordEdits(pasted, pair.target)
        }
    }

    /// Totals over the corrections, and how many of the rest got worse.
    static func judge(_ pairs: [Pair], before: [Int], after: [Int]) -> (before: Int, after: Int, broken: Int) {
        let corrected = pairs.indices.filter { pairs[$0].corrected }
        return (corrected.reduce(0) { $0 + before[$1] }, corrected.reduce(0) { $0 + after[$1] },
                pairs.indices.count { !pairs[$0].corrected && after[$0] > before[$0] })
    }

    static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber || $0.isWhitespace || $0 == "'" }
    }

    /// Edit distance over whitespace-split words, so punctuation and case count.
    static func wordEdits(_ a: String, _ b: String) -> Int {
        let a = a.split(whereSeparator: \.isWhitespace), b = b.split(whereSeparator: \.isWhitespace)
        var row = Array(0...b.count)
        for i in stride(from: 1, through: a.count, by: 1) {
            var diagonal = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                (diagonal, row[j]) = (row[j], min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1)))
            }
        }
        return row[b.count]
    }
}
