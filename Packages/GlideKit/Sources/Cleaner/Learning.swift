import Foundation
import GlideCore
import os

/// Nightly personal tuning on this Mac. Both model families use the same held-out gate.
extension Cleaner {
    /// A transcript and the text the user kept for it.
    public struct Pair: Sendable {
        public let input: String
        public let target: String
        /// The dictation it came from, so a pair training can't learn can be shown to the user.
        public let id: UUID?
        /// Judges the add-on instead of teaching it.
        public let heldOut: Bool
        public let corrected: Bool
        public init(input: String, target: String, id: UUID? = nil, heldOut: Bool = false, corrected: Bool = true) {
            self.corrected = corrected
            (self.input, self.target, self.id, self.heldOut) = (input, target, id, heldOut)
        }
    }

    /// Word edits from the model's output to the kept text, summed over the held-out pairs.
    public struct Report: Sendable, Codable {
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
        public var kept: Bool { (validation?.improved ?? (after < before)) && (broken ?? 0) == 0 }
    }

    /// Why a run ended without a result.
    public enum Stop: String, Sendable, Codable, Error {
        /// On battery or in Low Power Mode.
        case unplugged
        /// macOS wanted the Mac for something else.
        case macNeeded
        case noSpeaker
        case dataChanged
        case disabled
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

    /// Trains a fresh add-on on `pairs` and keeps it only if it beats the current model on held-out pairs, so a bad
    /// night changes nothing. Ends early once `shouldStop` gives a reason.
    public func learn(from pairs: [Pair], shouldStop: @escaping @Sendable () -> Stop?) async -> Result<Report, Stop> {
        guard isReady, let engine, !learning else { return .failure(.failed) }
        learning = true
        defer { learning = false }
        let train = pairs.filter { !$0.heldOut }, heldOut = pairs.filter(\.heldOut)
        guard !train.isEmpty, !heldOut.isEmpty else { return .failure(.failed) }
        defer { try? FileManager.default.removeItem(at: staging) }
        let checkStop: @Sendable () throws -> Void = { if let reason = shouldStop() { throw reason } }
        do {
            if let tern = engine as? TernEngine {
                return .success(try await learnTern(tern, train: train, heldOut: heldOut, checkStop: checkStop))
            }
            guard let engine = engine as? NeuralEngine else { throw Stop.failed }
            var baseline: [Int] = []
            for pair in heldOut + Self.safety {
                try checkStop()
                baseline.append(try Self.errors(pair, engine, wordsOnly: baseline.count >= heldOut.count))
                await Task.yield()
            }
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
                guard epochLosses.allSatisfy(\.isFinite), heldOutLoss.before.isFinite, heldOutLoss.after.isFinite else { throw Stop.failed }
                // Fixes that disagree with the rest are learned last, by rote, so their loss stays high after the first epoch.
                // The first is left out: it is mostly loss from before any learning, and its order is random.
                let settled = losses.count > 1 ? Array(losses.dropFirst()) : losses
                let effort = train.indices.map { i in settled.reduce(0) { $0 + $1[i] } / Float(settled.count) }
                hardToLearn = Self.outliers(zip(train, effort).map { ($0.corrected ? $0.id : nil, $1) })
                // A copy of the model (APFS clones it, so it costs no space until written) with the add-on in its bodies.
                try? FileManager.default.removeItem(at: staging)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                for body in ["body0.mlpackage", "body1.mlpackage"] {
                    try FileManager.default.copyItem(at: directory.appendingPathComponent(body), to: staging.appendingPathComponent(body))
                }
                try trainer.write(to: staging)
            }
            try checkStop()
            let tuned = try await NeuralEngine(directory: directory, head: engine.head, training: staging)
            var validation = Validation()
            for (pair, before) in zip(heldOut, baseline) {
                try checkStop()
                validation.score(corrected: pair.corrected, before: before, after: try Self.errors(pair, tuned))
                await Task.yield()
            }
            var broken = 0
            for (pair, before) in zip(Self.safety, baseline.dropFirst(heldOut.count)) {
                try checkStop()
                if try Self.errors(pair, tuned, wordsOnly: true) > before { broken += 1 }
                await Task.yield()
            }
            try checkStop()
            let report = Report(trained: train.count, heldOut: heldOut.count, before: validation.before, after: validation.after,
                                epochLosses: epochLosses, heldOutLossBefore: heldOutLoss.before, heldOutLossAfter: heldOutLoss.after,
                                hardToLearn: hardToLearn, broken: broken, validation: validation)
            guard report.kept else { return .success(report) }
            // Leave the shipped weights and shared head intact for reset and rollback.
            _ = try FileManager.default.replaceItemAt(directory.appendingPathComponent("personal"), withItemAt: staging)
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

    static func errors(_ pair: Pair, _ engine: any CleanupDecoder, wordsOnly: Bool = false) throws -> Int {
        let text = try checked(engine.generate(pair.input), for: pair.input) ?? ""
        if wordsOnly { return wordEditDistance(normalizedWords(text), normalizedWords(pair.target)) }
        return wordEditDistance(text.split(whereSeparator: \.isWhitespace).map(String.init),
                                pair.target.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}

extension Cleaner.Report {
    public init(trained: Int, validation: Validation) {
        self.init(trained: trained, heldOut: validation.corrected + validation.untouched,
                  before: validation.before, after: validation.after, epochLosses: [],
                  heldOutLossBefore: 0, heldOutLossAfter: 0, hardToLearn: [], validation: validation)
    }
}
