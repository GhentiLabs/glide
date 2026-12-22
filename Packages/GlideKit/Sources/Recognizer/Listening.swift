import FluidAudio
import Foundation
import GlideCore

extension SpeechRecognizer {
    /// Listens to a dictation again, for its word times and for checking an edit against what was said.
    /// Downloads the CTC model if the vocabulary hasn't yet.
    public func hear(_ samples: [Float]) async throws -> Hearing {
        let (result, audio) = try await decode(samples)
        let tokens = result.tokenTimings ?? []
        let words = buildWordTimings(from: tokens)
        let models = try await ctcModels()
        let speech = try await CtcKeywordSpotter(models: models)
            .spotKeywordsWithLogProbs(audioSamples: audio, customVocabulary: CustomVocabularyContext(terms: []))
        let tokenizer = try await CtcTokenizer.load(from: models.directory ?? CtcModels.defaultCacheDirectory(for: models.variant))
        let confidence = words.map { word in
            tokens.filter { $0.startTime >= word.startTime && $0.startTime < word.endTime }.map(\.confidence).min() ?? 1
        }
        return Hearing(words: words.map { Meeting.Word($0.word, $0.startTime, $0.endTime) }) { text, range in
            Listening.said(
                text, insteadOf: range, of: words, confidence: confidence,
                speech: speech.logProbs, frame: speech.frameDuration, encode: tokenizer.encode)
        }
    }
}

enum Listening {
    /// Set on 279 public clips, checked on 174 others: every replaced mishearing passes, and 1 in 77 synonyms and no added words do.
    static let clearlySaid: Float = -4, clearlyNotSaid: Float = -12, doubtful: Float = 0.8

    /// Compares how well the audio fits `text` and what the recognizer heard, both between the same neighbours.
    static func said(
        _ text: [String], insteadOf range: Range<Int>, of words: [WordTiming], confidence: [Float],
        speech: [[Float]], frame: Double, encode: (String) -> [Int]
    ) -> Hearing.Support {
        let heard = words.map(\.word)
        // The audio spells numbers out, so digits never fit it.
        guard frame > 0, !(text + heard[range]).contains(where: { $0.contains(where: \.isNumber) }) else { return .unsure }
        let around = max(0, range.lowerBound - 2)..<min(words.count, range.upperBound + 2)
        guard !around.isEmpty else { return .unsure }
        let from = max(0, Int((words[around.lowerBound].startTime - 0.12) / frame))
        let to = min(speech.count, Int((words[around.upperBound - 1].endTime + 0.2) / frame) + 1)
        guard from < to else { return .unsure }
        func fit(_ middle: [String]) -> Float {
            let sentence = (heard[around.lowerBound..<range.lowerBound] + middle + heard[range.upperBound..<around.upperBound])
                .map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }.joined(separator: " ")
            // The model writes some names with capitals and some without, so take whichever fits.
            return max(likelihood(of: encode(sentence), in: speech[from..<to]), likelihood(of: encode(sentence.lowercased()), in: speech[from..<to]))
        }
        let before = fit(Array(heard[range]))
        guard before.isFinite else { return .unsure }
        let gain = fit(text) - before
        if gain > clearlySaid { return .yes }
        if gain < clearlyNotSaid { return .no }
        return confidence[range].contains { $0 < doubtful } ? .yes : .unsure
    }

    /// The log-probability that the frames spell `tokens`, over every way of spacing them out (CTC's forward pass).
    static func likelihood(of tokens: [Int], in frames: ArraySlice<[Float]>, blank: Int = ContextBiasingConstants.defaultBlankId) -> Float {
        let states = [blank] + tokens.flatMap { [$0, blank] }
        var paths = [Float](repeating: -.infinity, count: states.count)
        paths[0] = 0
        for frame in frames {
            // Backwards, so each state still reads the frame before.
            for i in states.indices.reversed() {
                var sum = paths[i]
                if i > 0 { sum = logAdd(sum, paths[i - 1]) }
                if i > 1, states[i] != blank, states[i] != states[i - 2] { sum = logAdd(sum, paths[i - 2]) }
                paths[i] = sum + frame[states[i]]
            }
        }
        return states.count == 1 ? paths[0] : logAdd(paths[states.count - 1], paths[states.count - 2])
    }

    private static func logAdd(_ a: Float, _ b: Float) -> Float {
        let high = max(a, b), low = min(a, b)
        return low == -.infinity ? high : high + log1p(exp(low - high))
    }
}
