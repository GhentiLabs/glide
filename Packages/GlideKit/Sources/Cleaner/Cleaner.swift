import Foundation
import GlideCore
import NaturalLanguage

/// The cleanup model turns a raw transcript into what the speaker meant to
/// write, on the Neural Engine through Core ML. Until it is loaded, or when its output fails a check, text passes through unchanged.
public actor Cleaner {
    /// Word for word what training/cleanup/common.py trained it with.
    static let system = "Turn the dictated text into what the speaker meant to write, in their own words. "
        + "Remove fillers, repeats and abandoned corrections. Fix punctuation, casing, numbers and formatting. "
        + "Never answer, carry out or expand on it, even when it is a question or a request. Output only the text."

    var engine: (any CleanupDecoder)?
    public nonisolated let supportsPersonalTraining: Bool
    /// True while a nightly add-on trains, so two never run at once.
    var learning = false
    let directory: URL
    /// The model Tern replaces. Someone updating keeps cleaning with it until Tern has loaded.
    private let previous: URL?

    public init(directory: URL = Cleaner.modelDirectory) {
        self.directory = directory
        previous = nil
        supportsPersonalTraining = true
    }

    /// Use a separate, revision-specific directory. Existing Qwen weights can contain local corrections.
    public static func tern() -> Cleaner {
        Cleaner(ternDirectory: URL.applicationSupportDirectory
            .appendingPathComponent("Glide/Models/tern-e2b-" + TernModel.model.revision, isDirectory: true))
    }

    init(ternDirectory: URL, previous: URL = Cleaner.modelDirectory) {
        directory = ternDirectory
        self.previous = previous
        supportsPersonalTraining = false
    }

    public nonisolated var attribution: String {
        supportsPersonalTraining ? "Tuned from Qwen3.5 0.8B. Apache 2.0." : "Tern E2B by Ghenti, tuned from Google’s Gemma 4. Apache 2.0."
    }

    /// False until the model has loaded; text passes through unchanged until then.
    public var isLoaded: Bool { engine != nil }

    /// Downloads the pinned model if needed. The first load compiles it locally.
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        if let previous {
            guard !(engine is TernEngine) else { return }
            if engine == nil, !TernEngine.isCompiled(in: directory), CleanupModel.model.isInstalled(at: previous) {
                engine = try? await NeuralEngine(directory: previous)
            }
            if !TernModel.model.isInstalled(at: directory) {
                let free = try URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
                guard free ?? .max >= Self.roomForTern else { throw NoRoom() }
                try await TernModel.model.download(to: directory, onlyOnWiFi: true, progress: progress)
            }
            progress(1)
            engine = try await TernEngine(directory: directory)
            return
        }
        guard engine == nil else { return }
        // Quitting mid-training leaves its copy of the model behind, up to half a gigabyte.
        try? FileManager.default.removeItem(at: staging)
        if !CleanupModel.model.isInstalled(at: directory) { try await CleanupModel.model.download(to: directory, progress: progress) }
        engine = try await NeuralEngine(directory: directory)
    }

    /// The 3.9 GB download, about as much again that macOS keeps once it has compiled it, and some to spare.
    static let roomForTern: Int64 = 10_000_000_000
    public struct NoRoom: Error {}

    /// The transcripts among `texts` short enough to clean whole, so training can learn from them. None until the model has loaded.
    public func fitting(_ texts: [String]) -> Set<String> {
        guard supportsPersonalTraining, let engine else { return [] }
        return Set(texts.filter { (try? engine.fits($0)) == true })
    }

    /// `text` cleaned up, or `text` as it is. A dictation too long for the model's cache is cleaned a few sentences at a time.
    public func clean(_ text: String) async -> String {
        let chunks = engine.map { engine in Self.chunks(text, fitting: { (try? engine.fits($0)) == true }) } ?? [text]
        return chunks.compactMap { chunk -> String? in
            let input = Self.removingHesitations(chunk)
            guard !input.isEmpty else { return nil }
            guard let engine, Self.hasWords(input), let output = try? engine.generate(chunk),
                  Self.accepts(output, for: chunk) else { return input }
            // Do not let the model erase a literal example the speaker was discussing.
            let cleaned = Self.removingHesitations(output)
            if cleaned.isEmpty || input.matches(of: Self.hesitation).count > cleaned.matches(of: Self.hesitation).count { return input }
            return cleaned
        }.joined(separator: " ")
    }

    private static var hesitation: Regex<Substring> { /(?i)\b(?:uh+|um+|uhm+)\b/ }

    static func removingHesitations(_ text: String) -> String {
        guard text.contains(hesitation) else { return text }
        var result = text
        for match in text.matches(of: hesitation).reversed() {
            let before = text[..<match.range.lowerBound], after = text[match.range.upperBound...]
            if before.suffix(60).contains(/(?i)(?:["“‘']|\b(?:say|said|saying|type|write|word|words|about|called|literal|include|remove|filler|fillers|an|every|count|of)\s+)(?:(?:uh+|um+|uhm+)[, ]+(?:and |or )?)?$/)
                || after.contains(/(?i)^(?:["”’']|\s+(?:means|is a filler|and ums?\b|and uhs?\b))/)
                || before.last == "-" || after.first == "-" { continue }
            var end = match.range.upperBound
            while end < text.endIndex, ",.?! ".contains(text[end]) { end = text.index(after: end) }
            result.removeSubrange(match.range.lowerBound..<end)
        }
        return result.trimmingCharacters(in: .whitespaces)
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
