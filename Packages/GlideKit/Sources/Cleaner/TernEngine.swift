import CoreML
import Foundation
import Tokenizers

/// Tern E2B. Each of the last four blocks reuses the last sliding and global KV pairs from block two.
final class TernEngine: CleanupDecoder {
    static let maxTokens = 512
    static let eos: Set<Int32> = [1, 106, 50]
    let tokenizer: any Tokenizer
    let K: Int
    private let tokensTable: Data
    private let layerTable: Data
    private let projection: MLModel
    private let blocks: [MLModel]
    private let states: [MLState]
    private let heads: [MLModel]
    private let opening: [Int32]
    var prefix: Int { opening.count }

    init(directory: URL, isolation: isolated (any Actor)? = #isolation) async throws {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let tok = try await AutoTokenizer.from(modelFolder: directory)
        tokenizer = tok
        opening = tok.encode(text: "<bos><|turn>system\n" + Cleaner.system + "<turn|>\n<|turn>user\n", addSpecialTokens: false).map(Int32.init)
        guard opening.starts(with: [2, 105, 9731, 107]), opening.suffix(3) == [105, 2364, 107] else { throw Invalid.tokenizer }
        tokensTable = try Data(contentsOf: directory.appendingPathComponent("tokens.bin"), options: .alwaysMapped)
        layerTable = try Data(contentsOf: directory.appendingPathComponent("layers.bin"), options: .alwaysMapped)
        var models: [MLModel] = []
        for name in ["project"] + (0..<7).map({ "body\($0)" }) + ["head0", "head1"] {
            let file = try await NeuralEngine.compiled(name, in: directory)
            models.append(try await MLModel.load(contentsOf: file, configuration: config))
        }
        guard let shape = models[0].modelDescription.inputDescriptionsByName["x"]?.multiArrayConstraint?.shape else { throw Invalid.input("x") }
        K = shape[0].intValue
        projection = models[0]
        blocks = Array(models[1...7])
        states = blocks.prefix(3).map { $0.makeState() }
        heads = Array(models.suffix(2))
        _ = try run(opening, at: 0, cacheOnly: true)
    }

    /// Only body6 changes. Its inputs are read-only and both decoders run on the same Cleaner actor.
    init(base: TernEngine, finalBlock: MLModel) {
        tokenizer = base.tokenizer
        K = base.K
        tokensTable = base.tokensTable
        layerTable = base.layerTable
        projection = base.projection
        blocks = Array(base.blocks.dropLast()) + [finalBlock]
        states = base.states
        heads = base.heads
        opening = base.opening
    }

    func promptIDs(_ text: String) throws -> [Int32] {
        opening + tokens(text.trimmingCharacters(in: .whitespacesAndNewlines)) + [106, 107, 105, 4368, 107]
    }

    // The prompt stays at the front. Causal masking hides stale positions until the next write.
    func resetPrompt() {}
    func rollback() -> (() -> Void)? { nil }

    func openingDraft(_ text: String) -> [Int32]? {
        let clean = Cleaner.removingHesitations(text)
        guard let first = clean.first else { return [] }
        var guess = first.uppercased() + clean.dropFirst()
        if guess.last?.isPunctuation == false {
            guess += guess.contains(/^(Can|Could|Do|Does|Is|Are|Will|Would|What|Where|How|When|Why)\s/) ? "?" : "."
        }
        return Array(tokens(guess).prefix { !Self.eos.contains($0) })
    }

    enum Invalid: Error { case tokenizer, table, input(String), output(String) }

    /// Each row stores two 4-bit values per byte and one fp16 scale and bias per 64 values.
    static func rows(_ ids: [Int32], in data: Data, width: Int, count: Int) throws -> MLMultiArray {
        let stride = width / 2 + width / 16
        guard width > 0, width % 64 == 0, data.count == stride * 262144,
              ids.count <= count, ids.allSatisfy({ 0 <= $0 && $0 < 262144 }) else { throw Invalid.table }
        let array = try MLMultiArray(shape: [NSNumber(value: count), NSNumber(value: width)], dataType: .float16)
        data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            array.withUnsafeMutableBufferPointer(ofType: Float16.self) { values, _ in
                values.baseAddress!.advanced(by: ids.count * width).update(repeating: 0, count: (count - ids.count) * width)
                for (i, id) in ids.enumerated() {
                    let offset = Int(id) * stride
                    for g in 0..<(width / 64) {
                        let p = offset + width / 2 + g * 2
                        let scale = src.loadUnaligned(fromByteOffset: p, as: Float16.self)
                        let bias = src.loadUnaligned(fromByteOffset: p + width / 32, as: Float16.self)
                        for j in 0..<32 {
                            let packed = src[offset + g * 32 + j]
                            let k = i * width + g * 64 + j * 2
                            values[k] = Float16(packed & 15) * scale + bias
                            values[k+1] = Float16(packed >> 4) * scale + bias
                        }
                    }
                }
            }
        }
        return array
    }

    func step(_ chunk: [Int32], positions: [Int], cacheOnly: Bool) throws -> [Int32] {
        try forward(chunk, positions: positions, cacheOnly: cacheOnly)
    }

    func forward(_ chunk: [Int32], positions: [Int], cacheOnly: Bool,
                 capture: (([String: MLMultiArray]) throws -> Void)? = nil) throws -> [Int32] {
        try autoreleasepool {
            let k = K
            func output(_ y: any MLFeatureProvider, _ name: String) throws -> MLMultiArray {
                guard let a = y.featureValue(for: name)?.multiArrayValue else { throw Invalid.output(name) }
                return a
            }
            var x = try Self.rows(chunk, in: tokensTable, width: 1536, count: k)
            let raw = try Self.rows(chunk, in: layerTable, width: 8960, count: k)
            let projected = try projection.prediction(from: MLDictionaryFeatureProvider(dictionary: ["x": x, "extra": raw]))
            let extra = try output(projected, "h")
            let local = NeuralEngine.inputs(positions: positions, active: chunk.count, K: k, max: Self.maxTokens, ropeDim: 0)
            var features = ["mask": try NeuralEngine.half(local.mask, [k, Self.maxTokens])]
            for (name, width, theta) in [("", 128, 10000.0), ("g", 256, 1_000_000.0)] {
                let angles = positions.flatMap { pos in
                    (0..<width).map { j in
                        width == 256 && j >= 64 ? 0.0 : Double(pos) / pow(theta, Double(j) / Double(width))
                    }
                }
                features["c" + name] = try NeuralEngine.half(angles.map { Float(cos($0)) }, [k, width])
                features["s" + name] = try NeuralEngine.half(angles.map { Float(sin($0)) }, [k, width])
            }
            features["write"] = try NeuralEngine.half(local.write, [Self.maxTokens, k])
            let part = try MLMultiArray(shape: [NSNumber(value: k), 1280], dataType: .float16)
            for (index, block) in blocks.enumerated() {
                try Task.checkCancellation()
                extra.withUnsafeBytes { src in
                    part.withUnsafeMutableBytes { dest, _ in
                        for row in 0..<k {
                            (dest.baseAddress! + row * 2560).copyMemory(
                                from: src.baseAddress! + (row * extra.strides[0].intValue + index * 1280) * 2, byteCount: 2560)
                        }
                    }
                }
                features["extra"] = part
                features["x"] = x
                if index == 6, let capture {
                    try capture(features)
                    return []
                }
                let input = try MLDictionaryFeatureProvider(dictionary: features)
                let y = try index < 3 ? block.prediction(from: input, using: states[index]) : block.prediction(from: input)
                x = try output(y, "h")
                if index == 2 {
                    // Later blocks only read the KV pairs written by the first three.
                    if cacheOnly { return [] }
                    features.removeValue(forKey: "write")
                    for name in ["ks","vs","kg","vg"] { features[name] = try output(y, name) }
                }
            }
            var best = [Float](repeating: -.infinity, count: chunk.count)
            var ids = [Int32](repeating: -1, count: chunk.count)
            let input = try MLDictionaryFeatureProvider(dictionary: ["h": x])
            // Each head alternates between the Neural Engine and the CPU, so side by side they fill each other's gaps.
            for (i, result) in try heads.concurrentMap({ try $0.prediction(from: input) }).enumerated() {
                let values = try output(result, "values"), indices = try output(result, "indices")
                for row in chunk.indices {
                    for col in 0..<8 {
                        let at = [NSNumber(value: row), NSNumber(value: col)]
                        let value = values[at].floatValue
                        if value > best[row] {
                            best[row] = value
                            ids[row] = indices[at].int32Value + Int32((8*i+col)*16384)
                        }
                    }
                }
            }
            guard ids.allSatisfy({ 0 <= $0 && $0 < 262144 }) else { throw Invalid.output("indices") }
            return ids
        }
    }
}

extension Array {
    func concurrentMap<Output>(_ transform: (Element) throws -> Output) throws -> [Output] {
        var results = [Result<Output, any Error>?](repeating: nil, count: count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let (elements, transform, buffer) = (self, transform, buffer)
            DispatchQueue.concurrentPerform(iterations: elements.count) { i in
                buffer[i] = Result { try transform(elements[i]) }
            }
        }
        return try results.map { try $0!.get() }
    }
}
