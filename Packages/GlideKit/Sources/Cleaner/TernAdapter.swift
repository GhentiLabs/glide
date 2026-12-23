import CoreML
import Foundation
import GlideCore

/// A sparse classifier over Gemma's last hidden state. The shipped heads only expose
/// each shard's winner, so learn when to revise that decision without unpacking the model.
struct TernAdapter: Codable {
    struct Sample {
        let predicted: Int32
        let target: Int32
        let hidden: [Float]
        let input: String
    }

    struct Decision: Codable {
        let token: Int32
        let center: [Float]
        let radius: Float
    }

    var decisions: [Int32: Decision] = [:]

    static func fit(_ samples: [Sample]) -> Self {
        var result = Self()
        for (prediction, group) in Dictionary(grouping: samples, by: \.predicted) {
            let changes = Dictionary(grouping: group.filter { $0.target != prediction }, by: \.target)
            // Never insert text from a one-off edit. Conflicting preferences keep the original prediction.
            let repeated = changes.filter { Set($0.value.map(\.input)).count >= 2 }
            guard repeated.count == 1, let (token, positives) = repeated.first else { continue }
            var center = [Float](repeating: 0, count: positives[0].hidden.count)
            for point in positives {
                for i in center.indices { center[i] += point.hidden[i] }
            }
            let distances = positives.map { Voices.distance($0.hidden, center) }.sorted()
            let nearestNegative = group.lazy.filter { $0.target != token }.map { Voices.distance($0.hidden, center) }.min() ?? 2
            // Withhold everything as far from the center as a known counterexample.
            let radius = min(nearestNegative, 2 * distances[distances.count / 2] + 0.01)
            if distances[0] < radius {
                result.decisions[prediction] = Decision(token: token, center: center, radius: radius)
            }
        }
        return result
    }

    func predict(_ token: Int32, hidden: @autoclosure () -> [Float]) -> Int32 {
        guard let decision = decisions[token], (0..<262144).contains(decision.token),
              Voices.distance(hidden(), decision.center) < decision.radius else { return token }
        return decision.token
    }
}

extension TernEngine {
    /// Teacher forcing. Position n predicts n+1, including the last prompt position and the end of turn.
    func samples(for pair: Cleaner.Pair) throws -> [TernAdapter.Sample] {
        let prompt = try promptIDs(pair.input)
        let answer = tokens(pair.target) + [106]
        let ids = Array(prompt.dropFirst(prefix)) + answer.dropLast()
        guard !ids.isEmpty, prefix + ids.count <= Self.maxTokens, answer.count <= Self.budget(tokens(pair.input).count) else { return [] }
        var samples: [TernAdapter.Sample] = []
        let first = prompt.count - 1
        let previous = adapter
        adapter = TernAdapter()
        defer { adapter = previous; collect = nil }
        collect = { position, predicted, hidden in
            guard position >= first else { return }
            samples.append(.init(predicted: predicted, target: answer[position - first], hidden: hidden, input: pair.input))
        }
        for i in stride(from: 0, to: ids.count, by: Self.K) {
            let end = min(i + Self.K, ids.count)
            _ = try run(Array(ids[i..<end]), at: prefix + i, cacheOnly: prefix + end <= first)
        }
        return samples
    }
}

extension Cleaner {
    /// Each inference finishes before yielding. Dictation never sees a half-trained candidate.
    func learnTern(_ engine: TernEngine, train: [Pair], heldOut: [Pair], checkStop: () throws -> Void) async throws -> Report {
        var samples: [TernAdapter.Sample] = [], trained = 0
        for pair in train {
            try checkStop()
            let points = try engine.samples(for: pair)
            if !points.isEmpty {
                samples += points
                trained += 1
            }
            await Task.yield()
        }
        guard trained > 0 else { throw Stop.failed }
        let candidate = TernAdapter.fit(samples)
        let current = engine.adapter
        var validation = Validation()
        for pair in heldOut {
            try checkStop()
            let before = try Self.errors(pair, engine)
            do {
                engine.adapter = candidate
                defer { engine.adapter = current }
                validation.score(corrected: pair.corrected, before: before, after: try Self.errors(pair, engine))
            }
            await Task.yield()
        }
        try checkStop()
        let report = Report(trained: trained, validation: validation)
        if report.kept {
            let data = try JSONEncoder().encode(candidate)
            try data.write(to: directory.appendingPathComponent(TernEngine.adapterName), options: .atomic)
            engine.adapter = candidate
        }
        return report
    }
}
