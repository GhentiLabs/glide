import CoreML
import Foundation
import GlideCore
import Tokenizers

/// The cleanup model as three Core ML programs (training/coreml/convert.py): two halves of 12 layers on the Neural Engine,
/// which keep the attention cache and the linear-attention state, and the greedy head on the GPU. The embedding is a row
/// read from `embed.bin`. Each call takes K tokens; greedy decoding checks the transcript's own tokens as guesses, K at a time.
final class NeuralEngine: CleanupDecoder {
    /// shortcut: 512 positions fit about 95 words with their reply; Cleaner cleans longer dictations a few sentences at a time.
    /// A model converted with 2048 doubled every cleanup's latency on the M1 Pro (Dec 2026), so reconvert only if that changes.
    static let maxTokens = 512, width = 1024
    let K = 16
    static let eos: Set<Int32> = [248_046, 248_044]
    /// The linear-attention state of each half. A rejected guess has already moved it, so it is saved around each guess.
    static let linear = [names(0..<9, "conv", "rec"), names(9..<18, "conv", "rec")]
    /// All state of each half, kept after the prompt opening every dictation shares.
    static let all = [names(0..<3, "k", "v") + linear[0], names(3..<6, "k", "v") + linear[1]]

    private let bodies: [MLModel]
    let head: MLModel
    private let states: [MLState]
    private let embed: Data
    let tokenizer: any Tokenizer
    var prefix = 0
    private var cached: [[String: Data]] = []

    /// `head` reuses one already loaded: training never changes it, and Core ML keeps another 500 MB for every copy it loads.
    /// It runs on the caller's actor, so the engine sharing that head never uses it at the same moment.
    init(directory: URL, head loaded: MLModel? = nil, training: URL? = nil, isolation: isolated (any Actor)? = #isolation) async throws {
        let ane = MLModelConfiguration(), gpu = MLModelConfiguration()
        ane.computeUnits = .cpuAndNeuralEngine
        gpu.computeUnits = .cpuAndGPU
        let source = training ?? directory
        var bodies: [MLModel] = []
        for name in ["body0", "body1"] {
            bodies.append(try await MLModel.load(contentsOf: try await Self.compiled(name, in: source), configuration: ane))
        }
        self.bodies = bodies
        if let loaded {
            head = loaded
        } else {
            head = try await MLModel.load(contentsOf: try await Self.compiled("head", in: directory), configuration: gpu)
        }
        states = bodies.map { $0.makeState() }
        embed = try Data(contentsOf: directory.appendingPathComponent("embed.bin"), options: .alwaysMapped)
        tokenizer = try await AutoTokenizer.from(modelFolder: directory)

        // The system prompt and the user turn's opening run once; every dictation starts from their state.
        let a = try promptIDs("a"), b = try promptIDs("b")
        prefix = zip(a, b).prefix { $0 == $1 }.count
        _ = try run(Array(a[..<prefix]), at: 0, cacheOnly: true)
        cached = snapshot(Self.all)
    }

    func resetPrompt() { restore(cached) }

    func rollback() -> (() -> Void)? {
        let saved = snapshot(Self.linear)
        return { self.restore(saved) }
    }

    func promptIDs(_ text: String) throws -> [Int32] {
        try tokenizer.applyChatTemplate(
            messages: [["role": "system", "content": Cleaner.system], ["role": "user", "content": text]],
            tools: nil, additionalContext: ["enable_thinking": false]
        ).map(Int32.init)
    }

    func step(_ chunk: [Int32], positions: [Int], cacheOnly: Bool) throws -> [Int32] {
        let n = chunk.count, rowBytes = Self.width * 2
        let x = try MLMultiArray(shape: [K, Self.width].map { NSNumber(value: $0) }, dataType: .float16)
        x.withUnsafeMutableBytes { out, _ in
            embed.withUnsafeBytes { rows in
                for (i, token) in (chunk + Array(repeating: 0, count: K - n)).enumerated() {
                    (out.baseAddress! + i * rowBytes).copyMemory(from: rows.baseAddress! + Int(token) * rowBytes, byteCount: rowBytes)
                }
            }
        }
        let i = Self.inputs(positions: positions, active: n, K: K, max: Self.maxTokens)
        let fixed: [String: MLFeatureValue] = [
            "cos": .init(multiArray: try Self.half(i.cos, [K, 64])), "sin": .init(multiArray: try Self.half(i.sin, [K, 64])),
            "mask": .init(multiArray: try Self.half(i.mask, [K, Self.maxTokens])),
            "write": .init(multiArray: try Self.half(i.write, [Self.maxTokens, K])),
            "active": .init(multiArray: try Self.half(i.active, [K])), "pick": .init(multiArray: try Self.half(i.pick, [3, 3 + K])),
        ]
        var h = x
        for (body, state) in zip(bodies, states) {
            var features = fixed
            features["x"] = .init(multiArray: h)
            guard let next = try body.prediction(from: MLDictionaryFeatureProvider(dictionary: features), using: state)
                .featureValue(for: "h")?.multiArrayValue else { throw EngineError.output("h") }
            h = next
        }
        if cacheOnly { return [] }
        guard let next = try head.prediction(from: MLDictionaryFeatureProvider(dictionary: ["h": MLFeatureValue(multiArray: h)]))
            .featureValue(for: "next")?.multiArrayValue else { throw EngineError.output("next") }
        return (0..<n).map { next[[0, NSNumber(value: $0)]].int32Value }
    }

    func snapshot(_ names: [[String]]) -> [[String: Data]] {
        zip(states, names).map { state, names in
            Dictionary(uniqueKeysWithValues: names.map { name in
                (name, state.withMultiArray(for: name) { array in array.withUnsafeBytes { Data($0) } })
            })
        }
    }

    func restore(_ saved: [[String: Data]]) {
        for (state, values) in zip(states, saved) {
            for (name, data) in values {
                state.withMultiArray(for: name) { array in array.withUnsafeMutableBytes { out, _ in _ = data.copyBytes(to: out) } }
            }
        }
    }

    /// What depends on positions, as training/coreml/qwen35.py's inputs_for builds it: rotary angles, the attention mask,
    /// where each token's key and value go, which tokens are real, and which conv inputs become the next conv state.
    struct Inputs: Equatable {
        var cos: [Float], sin: [Float], mask: [Float], write: [Float], active: [Float], pick: [Float]
    }

    static func inputs(positions: [Int], active n: Int, K: Int, max: Int, ropeDim: Int = 64, theta: Double = 1e7) -> Inputs {
        let half = ropeDim / 2
        var i = Inputs(cos: [], sin: [], mask: Array(repeating: -1e4, count: K * max), write: Array(repeating: 0, count: max * K),
                       active: (0..<K).map { $0 < n ? 1 : 0 }, pick: Array(repeating: 0, count: 3 * (3 + K)))
        for p in positions {
            let angles = (0..<half).map { Double(p) / pow(theta, Double(2 * $0) / Double(ropeDim)) }
            i.cos += Array(repeating: angles.map { Float(Foundation.cos($0)) }, count: 2).joined()
            i.sin += Array(repeating: angles.map { Float(Foundation.sin($0)) }, count: 2).joined()
        }
        for t in 0..<n { i.write[positions[t] * K + t] = 1 }
        for t in 0..<K {
            let upto = n > 0 ? positions[min(t, n - 1)] : 0
            for j in 0...upto { i.mask[t * max + j] = 0 }
        }
        for r in 0..<3 { i.pick[r * (3 + K) + n + r] = 1 }
        return i
    }

    static func half(_ values: [Float], _ shape: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
        array.withUnsafeMutableBufferPointer(ofType: Float16.self) { out, _ in
            for (j, v) in values.enumerated() { out[j] = Float16(v) }
        }
        return array
    }

    /// Compiles a downloaded package once and keeps the result next to it.
    static func compiled(_ name: String, in directory: URL) async throws -> URL {
        let target = directory.appendingPathComponent("compiled/\(name).mlmodelc")
        defer {
            let source = directory.appendingPathComponent("\(name).mlpackage/Data/com.apple.CoreML/weights/weight.bin")
            shareIdenticalWeights(source, target.appendingPathComponent("weights/weight.bin"))
        }
        if FileManager.default.fileExists(atPath: target.path) { return target }
        let temporary = try await MLModel.compileModel(at: directory.appendingPathComponent("\(name).mlpackage"))
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Swapped in whole, so a load racing this one finds either no folder or a complete one.
        _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
        return target
    }

    /// Core ML can copy a gigabyte of immutable weights verbatim. Training writes only to a separate staging copy.
    static func shareIdenticalWeights(_ source: URL, _ compiled: URL) {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: compiled.path),
              attributes[.referenceCount] as? Int == 1,
              fm.contentsEqual(atPath: source.path, andPath: compiled.path) else { return }
        let link = compiled.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard (try? fm.linkItem(at: source, to: link)) != nil else { return }
        // Atomic replacement leaves the compiled model usable if linking is unsupported or interrupted.
        if rename(link.path, compiled.path) != 0 { try? fm.removeItem(at: link) }
    }

    private static func names(_ layers: Range<Int>, _ a: String, _ b: String) -> [String] {
        layers.flatMap { ["\(a)\($0)", "\(b)\($0)"] }
    }

    enum EngineError: Error { case output(String) }
}

/// A guess can be overwritten in Gemma's KV cache. Qwen also has recurrent state to roll back.
protocol CleanupDecoder: AnyObject {
    /// Tokens the model takes a call.
    var K: Int { get }
    static var maxTokens: Int { get }
    static var eos: Set<Int32> { get }
    var tokenizer: any Tokenizer { get }
    var prefix: Int { get }
    func promptIDs(_ text: String) throws -> [Int32]
    func step(_ chunk: [Int32], positions: [Int], cacheOnly: Bool) throws -> [Int32]
    func openingDraft(_ text: String) -> [Int32]?
    func resetPrompt()
    func rollback() -> (() -> Void)?
}

extension CleanupDecoder {
    // Recurrent state cannot roll back just the unconfirmed tail of a prompt.
    func openingDraft(_ text: String) -> [Int32]? { nil }

    /// Greedy cleanup of `text`, nil when the prompt and the longest allowed reply don't fit in the cache or the reply outgrows its budget.
    func generate(_ text: String, style: WritingStyle = .natural, speculate: Bool = true, earlier: EarlyParts.Draft? = nil) throws -> String? {
        let ids = try promptIDs(style.turn(text))
        let raw = tokens(text)
        let budget = Self.budget(raw.count)
        guard ids.count + budget + Self.splitPointReserve <= Self.maxTokens else { return nil }
        resetPrompt()
        // Fill spare positions in the prompt's last block with guesses. Accept only the model's own predictions.
        let proposal = speculate ? openingDraft(text) : nil
        let prior = earlier.flatMap { revisedDraft($0, proposal: proposal) }
        let suffix = Array(ids[prefix...])
        let spare = (K - suffix.count % K) % K
        let guesses = (prior ?? proposal ?? []).prefix(spare)
        let predictions = try run(suffix + guesses, at: prefix).suffix(guesses.count + 1)
        var out = zip(guesses, predictions).prefix { $0 == $1 }.map { $0.0 }
        var next = predictions[predictions.startIndex + out.count]
        var pos = ids.count + out.count
        let draft = proposal ?? raw
        let keys = draft.map(key)
        while !Self.eos.contains(next), out.count < budget {
            out.append(next)
            // Guess that the reply continues like the transcript does after the longest recent run of output found in it,
            // compared without case or punctuation, so "Um," matches "um".
            var guess: [Int32] = []
            let room = min(K, Self.maxTokens - pos) - 1
            if let prior, prior.count > out.count, prior.starts(with: out) {
                guess = Array(prior.dropFirst(out.count).prefix(room))
            } else if speculate {
                let tail = out.suffix(4).map(key)
                for back in stride(from: tail.count, to: 0, by: -1) where keys.count >= back {
                    let want = Array(tail.suffix(back))
                    if let hit = (0...(keys.count - back)).first(where: { Array(keys[$0..<($0 + back)]) == want }) {
                        guess = Array(draft[(hit + back)..<min(hit + back + room, draft.count)])
                        break
                    }
                }
            }
            let feed = [next] + guess
            let undo = guess.isEmpty ? nil : rollback()
            var predicted = try run(feed, at: pos)
            var agreed = 0
            while agreed < guess.count, predicted[agreed] == guess[agreed] { agreed += 1 }
            if agreed < guess.count, let undo {
                undo()
                predicted = try run(Array(feed[...agreed]), at: pos)
            }
            out += guess[..<agreed]
            pos += agreed + 1
            next = predicted[agreed]
        }
        guard Self.eos.contains(next), out.count <= budget else { return nil }
        return tokenizer.decode(tokens: out.filter { !Self.eos.contains($0) }.map(Int.init), skipSpecialTokens: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func revisedDraft(_ earlier: EarlyParts.Draft, proposal: [Int32]?) -> [Int32]? {
        guard let proposal, proposal.count >= K, let previous = openingDraft(earlier.input) else { return nil }
        let shared = zip(previous, proposal).prefix { $0 == $1 }.count
        guard shared >= K, let cleaned = openingDraft(earlier.output) else { return nil }
        return cleaned.starts(with: proposal.prefix(shared)) ? nil : cleaned
    }

    /// Whether the prompt and the longest allowed reply to `text` fit in the cache.
    func fits(_ text: String, style: WritingStyle = .natural) throws -> Bool {
        try promptIDs(style.turn(text)).count + Self.budget(tokens(text).count) + Self.splitPointReserve <= Self.maxTokens
    }

    static var splitPointReserve: Int { 16 }

    /// Room for numbers and punctuation, never for an essay.
    static func budget(_ draft: Int) -> Int { 2 * draft + 50 }

    func tokens(_ text: String) -> [Int32] {
        tokenizer.encode(text: text, addSpecialTokens: false).map(Int32.init)
    }

    private func key(_ token: Int32) -> String {
        String(tokenizer.decode(tokens: [Int(token)], skipSpecialTokens: false).lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Only the final block needs predictions. Earlier blocks just fill the cache.
    func run(_ tokens: [Int32], at start: Int, cacheOnly: Bool = false) throws -> [Int32] {
        var out: [Int32] = []
        for i in stride(from: 0, to: tokens.count, by: K) {
            try Task.checkCancellation()
            let chunk = Array(tokens[i..<min(i + K, tokens.count)])
            let positions = chunk.indices.map { start + i + $0 } + Array(repeating: start + i + chunk.count - 1, count: K - chunk.count)
            out = try step(chunk, positions: positions, cacheOnly: cacheOnly || i + K < tokens.count)
        }
        return out
    }
}

extension WritingStyle {
    /// Tern was post-trained with the style on its own line, after the cached opening.
    func turn(_ text: String) -> String {
        self == .natural ? text : "<style>\(rawValue)</style>\n" + text
    }
}
