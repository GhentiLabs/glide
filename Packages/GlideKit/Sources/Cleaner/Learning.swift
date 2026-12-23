import Foundation
import GlideCore
import MLX
import os

/// Nightly personal tuning on this Mac. Both model families use the same held-out gate.
extension Cleaner {
    public typealias Pair = CleanupPair
    public typealias Report = TrainingReport
    public typealias Stop = TrainingStop

    /// Where the tuned copy of the model is built before it replaces the current one.
    var staging: URL { directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent + ".learning") }

    /// Foundation raises an Objective-C exception if shouldDefer is read outside a scheduled activity.
    public static func stopReason(automatic: Bool, externalPower: () -> Bool, shouldDefer: () -> Bool) -> Stop? {
        guard automatic else { return nil }
        if !externalPower() { return .unplugged }
        return shouldDefer() ? .macNeeded : nil
    }

    static let epochs = 5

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
            var baseline: [Int] = []
            let tests = heldOut + Self.safety
            for (index, pair) in tests.enumerated() {
                try checkStop()
                baseline.append(try Self.errors(pair, engine, wordsOnly: index >= heldOut.count))
                await Task.yield()
            }
            let epochLosses: [Float], heldOutLoss: (before: Float, after: Float), hardToLearn: [UUID]
            // In its own scope so the trainer's weights are freed before the tuned model compiles and loads.
            do {
                let previousLimit = Memory.cacheLimit
                defer {
                    Trainer.releaseMemory()
                    Memory.cacheLimit = previousLimit
                }
                Memory.cacheLimit = 128 * 1024 * 1024
                let trainer = Trainer(try engine.trainingWeights(in: directory))
                var examples: [TrainingExample] = [], heldOutExamples: [TrainingExample] = []
                for pair in pairs {
                    try checkStop()
                    let prompt = try engine.promptIDs(pair.input)
                    let answer = engine.tokens(pair.target) + [engine.turnEnd]
                    let example = try trainer.backend.example(prompt: prompt, answer: answer)
                    if pair.heldOut { heldOutExamples.append(example) } else { examples.append(example) }
                    await Task.yield()
                }
                let lossBefore = try trainer.loss(on: heldOutExamples, checkStop: checkStop)
                let losses = try await trainer.train(on: examples, epochs: Self.epochs, checkStop: checkStop)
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
                try trainer.write(from: directory, to: staging)
            }
            try checkStop()
            let tuned = try await engine.candidate(in: directory, staging: staging, isolation: self)
            var validation = Validation(), broken = 0
            for (index, pair) in tests.enumerated() {
                try checkStop()
                let safety = index >= heldOut.count
                let after = try Self.errors(pair, tuned, wordsOnly: safety)
                if safety {
                    if after > baseline[index] { broken += 1 }
                } else {
                    validation.score(corrected: pair.corrected, before: baseline[index], after: after)
                }
                await Task.yield()
            }
            try checkStop()
            let report = Report(trained: train.count, validation: validation,
                                epochLosses: epochLosses, heldOutLossBefore: heldOutLoss.before, heldOutLossAfter: heldOutLoss.after,
                                hardToLearn: hardToLearn, broken: broken)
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
