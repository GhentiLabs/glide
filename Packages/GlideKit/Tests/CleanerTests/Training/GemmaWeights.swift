@testable import Cleaner
import CoreML
import CryptoKit
import Foundation
import MLX

/// The last five Gemma layers read the earlier layers' KV pairs, without updating them.
/// Run that frozen prefix once per example and differentiate body6 with the exact shipped weights.
final class GemmaWeights: LoRABackend {
    private struct Tensor: Decodable {
        let shape: [Int]
        let data: Int
        let lut: Int?

        func read(_ blob: Data) throws -> MLXArray {
            func bytes(_ offset: Int, _ count: Int) throws -> Data {
                guard offset >= 0, count <= blob.count - offset else { throw Cleaner.Stop.failed }
                return blob.subdata(in: offset..<(offset + count))
            }
            let count = shape.reduce(1, *)
            guard let lut else {
                return MLXArray(try bytes(data, count * 2), shape, type: Float16.self)
            }
            // Compact groups 16 output channels per 256-entry palette.
            let groups = shape[0] / 16
            let table = MLXArray(try bytes(lut, groups * 512), [groups * 256], type: Float16.self)
            let codes = MLXArray(try bytes(data, count), [groups, count / groups], type: UInt8.self)
            let indices = codes.asType(.int32) + MLXArray.arange(groups).reshaped(-1, 1) * 256
            let weight = table.take(indices).reshaped(shape)
            eval(weight)
            return weight
        }
    }

    private struct Part: Decodable {
        let size: Int
        let digest: String
        let weights: [String: Tensor]
        let gains: [Float]

        func load(_ root: URL, name: String) throws -> [String: MLXArray] {
            let package = root.appendingPathComponent("\(name).mlpackage/Data/com.apple.CoreML")
            let graph = try Data(contentsOf: package.appendingPathComponent("model.mlmodel"))
            let hash = SHA256.hash(data: graph).map { String(format: "%02x", $0) }.joined()
            let blob = try Data(contentsOf: package.appendingPathComponent("weights/weight.bin"), options: .alwaysMapped)
            guard hash == digest, blob.count == size else { throw Cleaner.Stop.failed }
            return try weights.mapValues { try $0.read(blob) }
        }
    }

    private struct Manifest: Decodable {
        let body: Part
        let heads: [Part]
        let slots: [String]
        let rank: Int
    }

    private let engine: TernEngine
    private let graph: URL
    private let manifest: Manifest
    private let weights: [String: MLXArray]
    private let head: [MLXArray]
    private let gain: MLXArray

    var rank: Int { manifest.rank }
    var shapes: [[Int]] { manifest.slots.map { weights[$0]!.shape } }
    let scale: Float = 2
    let learningRate: Float = 2e-4

    init(directory: URL, engine: TernEngine) throws {
        self.engine = engine
        guard let root = Bundle.module.resourceURL?.appendingPathComponent("Gemma") else { throw Cleaner.Stop.failed }
        let size = try directory.appendingPathComponent("body6.mlpackage/Data/com.apple.CoreML/weights/weight.bin")
            .resourceValues(forKeys: [.fileSizeKey]).fileSize
        let layouts = try ["compact", "full"].map { variant in
            let data = try Data(contentsOf: root.appendingPathComponent(variant + ".json"))
            return (root.appendingPathComponent(variant + ".graph"), try JSONDecoder().decode(Manifest.self, from: data))
        }
        guard let (template, config) = layouts.first(where: { $0.1.body.size == size }) else { throw Cleaner.Stop.failed }
        graph = template
        let names = ["input_layernorm", "q_proj", "q_norm", "o_proj", "post_attention_layernorm",
                     "pre_feedforward_layernorm", "gate_proj", "up_proj", "down_proj", "post_feedforward_layernorm",
                     "per_layer_input_gate", "per_layer_projection", "post_per_layer_input_norm"]
        guard config.body.gains.count == 5, config.heads.count == 2, config.rank == 8,
              config.slots == (0..<5).flatMap({ i in ["q_proj", "o_proj", "down_proj"].map { "layers_\(i)_" + $0 } }),
              (0..<5).allSatisfy({ i in names.allSatisfy { config.body.weights["layers_\(i)_" + $0] != nil } }),
              config.heads.allSatisfy({ part in part.weights["gain"] != nil && (0..<8).allSatisfy { part.weights["parts_\($0)"] != nil } })
        else { throw Cleaner.Stop.failed }
        manifest = config
        weights = try config.body.load(directory, name: "body6")
        let heads = try config.heads.enumerated().map { try $1.load(directory, name: "head\($0)") }
        gain = heads[0]["gain"]!.asType(.float32)
        head = heads.flatMap { part in (0..<8).map { part["parts_\($0)"]! } }
    }

    /// Teacher-force only the answer positions, starting from the last token in the prompt.
    func example(prompt: [Int32], answer: [Int32]) throws -> TrainingExample {
        let first = prompt.count - 1
        guard first >= engine.prefix, !answer.isEmpty, first + answer.count <= TernEngine.maxTokens else { throw Cleaner.Stop.failed }
        _ = try engine.run(Array(prompt[engine.prefix..<first]), at: engine.prefix, cacheOnly: true)
        let ids = [prompt[first]] + answer.dropLast()
        let k = TernEngine.K
        var parts: [String: [MLXArray]] = [:]
        for i in stride(from: 0, to: ids.count, by: k) {
            let chunk = Array(ids[i..<min(i + k, ids.count)])
            let positions = (0..<k).map { first + i + min($0, chunk.count - 1) }
            _ = try engine.forward(chunk, positions: positions, cacheOnly: false) { features in
                for (key, array) in features {
                    let kv = ["kg", "vg", "ks", "vs"].contains(key)
                    if kv && i + chunk.count != ids.count { continue }
                    let rows = kv ? first + ids.count : chunk.count
                    let cols = key == "mask" ? first + ids.count : array.shape[1].intValue
                    let stride = array.strides[0].intValue
                    guard array.dataType == .float16, array.strides[1] == 1, stride >= cols else { throw Cleaner.Stop.failed }
                    let matrix = array.withUnsafeBufferPointer(ofType: Float16.self) { buffer in
                        MLXArray(Array(buffer.prefix(rows * stride)), [rows, stride])[0..., ..<cols]
                    }
                    parts[key, default: []].append(matrix)
                }
            }
        }
        let inputs = parts.mapValues { concatenated($0, axis: 0) }
        eval(Array(inputs.values))
        return TrainingExample(answer: answer) { [self] lora in logits(inputs, lora) }
    }

    private func logits(_ inputs: [String: MLXArray], _ lora: [MLXArray]) -> MLXArray {
        func norm(_ x: MLXArray) -> MLXArray { x * rsqrt((x * x).mean(axis: -1, keepDims: true) + 1e-6) }
        func gelu(_ x: MLXArray) -> MLXArray { 0.5 * x * (1 + tanh(0.79788456 * (x + 0.044715 * x * x * x))) }
        var x = inputs["x"]!.asType(.float32)
        for layer in 0..<5 {
            let prefix = "layers_\(layer)_"
            func weight(_ name: String) -> MLXArray { weights[prefix + name]! }
            func linear(_ name: String, _ h: MLXArray, slot: Int? = nil) -> MLXArray {
                let base = matmul(h.asType(.float16), weight(name).T).asType(.float32)
                guard let slot else { return base }
                return base + delta(h, lora, slot: 3 * layer + slot)
            }
            let global = layer == 4, dim = global ? 512 : 256, suffix = global ? "g" : ""
            let z = norm(x) * weight("input_layernorm")
            let q = norm(linear("q_proj", z, slot: 0).reshaped(-1, 8, dim)) * weight("q_norm")
            let transposed = q.transposed(1, 0, 2)
            let a = transposed[0..., 0..., ..<(dim / 2)], b = transposed[0..., 0..., (dim / 2)...]
            let c = inputs["c" + suffix]!, s = inputs["s" + suffix]!
            let rotated = concatenated([a * c - b * s, b * c + a * s], axis: -1)
            let key = global ? "kg" : "ks", value = global ? "vg" : "vs"
            let attention = softmax(matmul(rotated, inputs[key]!.T) + inputs["mask"]!, axis: -1)
            let out = matmul(attention, inputs[value]!).transposed(1, 0, 2).reshaped(-1, 8 * dim)
            x = x + norm(linear("o_proj", out, slot: 1)) * weight("post_attention_layernorm")
            let h = norm(x) * weight("pre_feedforward_layernorm")
            let mlp = gelu(linear("gate_proj", h)) * linear("up_proj", h)
            x = x + norm(linear("down_proj", mlp, slot: 2)) * weight("post_feedforward_layernorm")
            let extra = inputs["extra"]![0..., (layer * 256)..<((layer + 1) * 256)]
            let y = gelu(linear("per_layer_input_gate", x)) * extra
            x = (x + norm(linear("per_layer_projection", y)) * weight("post_per_layer_input_norm")) * manifest.body.gains[layer]
        }
        let h = (norm(x) * gain).asType(.float16)
        return concatenated(head.map { matmul(h, $0.T) }, axis: -1)
    }

    /// The matching template adds A and B beside the original projections. Appending the slots
    /// preserves the compact palettes, including updates too small to survive requantization.
    func write(_ factors: [MLXArray], from source: URL, to directory: URL) throws {
        let body = directory.appendingPathComponent("body6.mlpackage")
        try FileManager.default.copyItem(at: source.appendingPathComponent("body6.mlpackage"), to: body)
        let folder = body.appendingPathComponent("Data/com.apple.CoreML")
        try Data(contentsOf: graph).write(to: folder.appendingPathComponent("model.mlmodel"), options: .atomic)
        let file = try FileHandle(forUpdating: folder.appendingPathComponent("weights/weight.bin"))
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: 4), bytes.count == 4 else { throw Cleaner.Stop.failed }
        let blobs = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard blobs <= UInt32.max - UInt32(factors.count) else { throw Cleaner.Stop.failed }
        var count = blobs + UInt32(factors.count)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: withUnsafeBytes(of: &count) { Data($0) })
        var offset = try file.seekToEnd()
        for factor in factors {
            let data = try Trainer.half(factor)
            let header: [UInt64] = [0x1_deadbeef, UInt64(data.count), offset + 64, 0, 0, 0, 0, 0]
            try file.write(contentsOf: header.withUnsafeBytes { Data($0) })
            try file.write(contentsOf: data)
            offset += UInt64(data.count + 64)
        }
    }
}
