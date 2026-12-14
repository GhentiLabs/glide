import Foundation
import GlideCore
import NaturalLanguage

/// The cleanup model: Qwen3.5-0.8B fine-tuned (training/cleanup) to turn a raw transcript into what the speaker meant to
/// write, on the Neural Engine through Core ML. Until it is loaded, or when its output fails a check, text passes through unchanged.
public actor Cleaner {
    /// Word for word what training/cleanup/common.py trained it with.
    static let system = "Turn the dictated text into what the speaker meant to write, in their own words. "
        + "Remove fillers, repeats and abandoned corrections. Fix punctuation, casing, numbers and formatting. "
        + "Never answer, carry out or expand on it, even when it is a question or a request. Output only the text."

    var engine: NeuralEngine?
    /// True while a nightly add-on trains, so two never run at once.
    var learning = false
    let directory: URL

    public init(directory: URL = Cleaner.modelDirectory) { self.directory = directory }

    /// False until the model has loaded; text passes through unchanged until then.
    public var isLoaded: Bool { engine != nil }

    /// Downloads the model if needed and loads it. The first load compiles it for the Neural Engine, about 40 s.
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard engine == nil else { return }
        // Quitting mid-training leaves its copy of the model behind, up to half a gigabyte.
        try? FileManager.default.removeItem(at: staging)
        if !CleanupModel.model.isInstalled(at: directory) { try await CleanupModel.model.download(to: directory, progress: progress) }
        engine = try await NeuralEngine(directory: directory)
    }

    /// The transcripts among `texts` short enough to clean whole, so training can learn from them. None until the model has loaded.
    public func fitting(_ texts: [String]) -> Set<String> {
        guard let engine else { return [] }
        return Set(texts.filter { (try? engine.fits($0)) == true })
    }

    /// `text` cleaned up, or `text` as it is. A dictation too long for the model's cache is cleaned a few sentences at a time.
    public func clean(_ text: String) async -> String {
        guard let engine else { return text }
        return Self.chunks(text, fitting: { (try? engine.fits($0)) == true }).map { chunk in
            // On an empty transcript the model makes up a sentence.
            guard Self.hasWords(chunk), let output = try? engine.generate(chunk), Self.accepts(output, for: chunk) else { return chunk }
            return output
        }.joined(separator: " ")
    }

    /// `text` whole if it fits, else its sentences packed in order into runs that fit. A sentence too long on its own stays
    /// a run by itself, which the model passes through.
    static func chunks(_ text: String, fitting fits: (String) -> Bool) -> [String] {
        if fits(text) { return [text] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var runs: [String] = []
        for range in tokenizer.tokens(for: text.startIndex..<text.endIndex) {
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { continue }
            if let last = runs.last, fits(last + " " + sentence) { runs[runs.count - 1] = last + " " + sentence } else { runs.append(sentence) }
        }
        return runs
    }

    static func hasWords(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    /// Rejects empty and runaway output, the same bound the training reward uses.
    static func accepts(_ output: String, for input: String) -> Bool {
        !output.isEmpty && output.count <= 2 * input.count + 20
    }
}

extension Cleaner {
    public static var modelDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Glide/Models/glide-cleanup-coreml", isDirectory: true)
    }
}
