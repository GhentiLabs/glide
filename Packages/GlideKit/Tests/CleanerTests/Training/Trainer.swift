@testable import Cleaner
import Foundation
import MLX

/// The backend owns its frozen forward pass and Core ML layout. The trainer owns all trainable tensors.
protocol LoRABackend {
    var shapes: [[Int]] { get }
    var rank: Int { get }
    var scale: Float { get }
    var learningRate: Float { get }
    func example(prompt: [Int32], answer: [Int32]) throws -> TrainingExample
    func write(_ factors: [MLXArray], from source: URL, to directory: URL) throws
}

extension LoRABackend {
    func delta(_ h: MLXArray, _ factors: [MLXArray], slot: Int) -> MLXArray {
        matmul(matmul(h, factors[2 * slot].T), factors[2 * slot + 1].T) * scale
    }
}

struct TrainingExample {
    let answer: [Int32]
    let logits: ([MLXArray]) -> MLXArray

    func loss(_ lora: [MLXArray]) -> MLXArray {
        let scores = logits(lora).asType(.float32)
        let targets = MLXArray(answer).reshaped(-1, 1)
        return (logSumExp(scores, axis: -1) - takeAlong(scores, targets, axis: -1).squeezed(axis: -1)).mean()
    }
}

final class Trainer {
    let backend: any LoRABackend
    private(set) var lora: [MLXArray]

    init(_ backend: any LoRABackend) {
        self.backend = backend
        // B starts at zero so the first pass measures the frozen model exactly.
        lora = backend.shapes.flatMap { shape -> [MLXArray] in
            let bound = 1 / Float(shape[1]).squareRoot()
            return [MLX.uniform(low: -bound, high: bound, [backend.rank, shape[1]]), MLXArray.zeros([shape[0], backend.rank])]
        }
    }

    static func half(_ value: MLXArray) throws -> Data {
        let half = value.asType(.float16).asArray(Float16.self)
        guard half.allSatisfy(\.isFinite) else { throw Cleaner.Stop.failed }
        return half.withUnsafeBytes { Data($0) }
    }

    func write(from directory: URL, to staging: URL) throws {
        let factors = lora.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element : $0.element * backend.scale }
        try backend.write(factors, from: directory, to: staging)
    }

    /// Mean loss over `examples` with the add-on as it stands; before training the add-on is zero, so this is the base model.
    func loss(on examples: [TrainingExample], checkStop: () throws -> Void) throws -> Float {
        var total: Float = 0
        for example in examples {
            try checkStop()
            total += example.loss(lora).item(Float.self)
        }
        return total / Float(max(examples.count, 1))
    }

    /// Adam over the add-on, one example a step. Each example's loss at its step in each epoch, `[epoch][example]`.
    func train(on examples: [TrainingExample], epochs: Int,
               checkStop: @Sendable () throws -> Void, isolation: isolated (any Actor)? = #isolation) async throws -> [[Float]] {
        let learningRate = backend.learningRate
        var m = lora.map { MLXArray.zeros(like: $0) }, v = m
        let (b1, b2, eps): (Float, Float, Float) = (0.9, 0.999, 1e-8)
        var t = 0
        var losses: [[Float]] = []
        for _ in 0..<epochs {
            var epoch = [Float](repeating: 0, count: examples.count)
            for index in examples.indices.shuffled() {
                let example = examples[index]
                try checkStop()
                t += 1
                let step = valueAndGrad({ [example.loss($0)] }, argumentNumbers: Array(lora.indices))
                let (values, grads) = step(lora)
                let (c1, c2) = (1 - pow(b1, Float(t)), 1 - pow(b2, Float(t)))
                for i in lora.indices {
                    m[i] = b1 * m[i] + (1 - b1) * grads[i]
                    v[i] = b2 * v[i] + (1 - b2) * grads[i] * grads[i]
                    lora[i] = lora[i] - learningRate * (m[i] / c1) / (sqrt(v[i] / c2) + eps)
                }
                eval(lora + m + v + values)
                epoch[index] = values[0].item(Float.self)
                guard epoch[index].isFinite else { throw Cleaner.Stop.failed }
                await Task.yield()
            }
            losses.append(epoch)
        }
        return losses
    }

    /// Hands MLX's cached buffers back to the system once training is over.
    static func releaseMemory() { Memory.clearCache() }
}
