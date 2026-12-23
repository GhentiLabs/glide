import Accelerate
import CoreML
import FluidAudio
import Foundation
import GlideCore

/// A nearest-neighbour classifier over Fluid Speech Pro's encoder. Only re-encode a window
/// when the decoder actually made a familiar mistake. The dictionary still gets first say.
public struct SpeechProfile: Codable, Sendable {
    struct Example: Codable, Sendable {
        let id: UUID
        let heard: [String]
        let word: String
        let vector: [Float]
        var radius: Float
    }

    struct Retry: Codable, Sendable {
        let rate: Float
        let margin: Float
    }

    struct Trial {
        let rate: Float
        let margin: Float
        let saved: Int
        let corrected: Bool
    }

    // shortcut: search two nearby rates, widen only after testing on more speakers.
    static let rates: [Float] = [0.96, 1.04]
    var retry: Retry?

    /// Fit a speaker-wide rate and confidence threshold on training audio only. Require
    /// at least two wins and no regressions at that threshold, including untouched speech.
    static func bestRetry(_ trials: [Trial]) -> Retry? {
        var best: Retry?, gain = 0
        for rate in rates {
            let runs = trials.filter { $0.rate == rate }
            let floor = runs.filter { $0.saved < 0 }.map(\.margin).max() ?? 0
            let wins = runs.filter { $0.corrected && $0.saved > 0 && $0.margin > floor }
            let saved = wins.reduce(0) { $0 + $1.saved }
            guard wins.count >= 2, saved > gain, let margin = wins.map(\.margin).min() else { continue }
            best = Retry(rate: rate, margin: margin)
            gain = saved
        }
        return best
    }

    /// Center on the majority voice. A shared Mac without a clear majority keeps the base model.
    static func mainVoice(_ prints: [[Float]]) -> [Float]? {
        var largest: [[Float]] = []
        for seed in prints.prefix(32) {
            let group = prints.filter { Voices.distance(seed, $0) < Voices.threshold }
            if group.count > largest.count { largest = group }
        }
        guard largest.count > prints.count / 2 else { return nil }
        return SpeakerUtilities.averageEmbeddings(largest)
    }

    var speaker: [Float] = []
    public var isActive: Bool { !examples.isEmpty || retry != nil }

    func recognizes(_ voice: [Float]) -> Bool {
        Voices.distance(speaker, voice) < Voices.threshold
    }

    var examples: [Example] = []
    public init() {}
    public var count: Int { examples.count }

    public mutating func remove(records: Set<UUID>) {
        examples.removeAll { records.contains($0.id) }
    }

    public mutating func forget(_ words: Set<String>) {
        examples.removeAll { words.contains($0.word.lowercased()) }
    }

    struct Observation {
        let range: Range<Int>
        let heard: [String]
        let vector: [Float]
    }

    mutating func protect(_ observations: [Observation]) {
        for observation in observations {
            for i in examples.indices where examples[i].heard == observation.heard {
                let distance = Voices.distance(examples[i].vector, observation.vector)
                examples[i].radius = min(examples[i].radius, distance * 0.8)
            }
        }
    }

    func applying(to text: String, observations: [Observation]) -> String {
        guard !observations.isEmpty else { return text }
        let words = text.ranges(of: /\S+/)
        var result = text, end = words.count
        for item in observations.sorted(by: { $0.range.upperBound > $1.range.upperBound }) {
            guard !item.range.isEmpty, item.range.lowerBound >= 0, item.range.upperBound <= end else { continue }
            let matches = examples.filter { $0.heard == item.heard && Voices.distance(item.vector, $0.vector) < $0.radius }
            guard let best = matches.first, matches.allSatisfy({ $0.word == best.word }) else { continue }
            let range = words[item.range.lowerBound].lowerBound..<words[item.range.upperBound - 1].upperBound
            guard let start = text[range].firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = text[range].lastIndex(where: { $0.isLetter || $0.isNumber }) else { continue }
            result.replaceSubrange(start..<text.index(after: last), with: best.word)
            end = item.range.lowerBound
        }
        return result
    }
}

extension SpeechRecognizer {
    public struct Training: Sendable {
        public let candidate: SpeechProfile
        public let trained: Int
        public let validation: Validation
    }

    /// Score playback with the same personal dictionary on both sides. Opus sometimes
    /// changes the decoder's output, so the historical text isn't a fair baseline.
    public func train(_ pairs: [SpeechPair], current: SpeechProfile,
                      samples: @Sendable (UUID) -> [Float]?, checkStop: @Sendable () throws -> Void) async throws -> Training {
        let version = vocabularyVersion
        var candidate = SpeechProfile(), validation = Validation(), trained = 0
        var trials: [SpeechProfile.Trial] = []
        var voices: [UUID: [Float]] = [:]
        for pair in pairs where !pair.heldOut {
            try checkStop()
            guard let audio = samples(pair.id) else { continue }
            let voice = try await voiceprint(audio)
            if !voice.isEmpty { voices[pair.id] = voice }
        }
        guard let speaker = SpeechProfile.mainVoice(pairs.compactMap { voices[$0.id] }) else { throw TrainingError.noSpeaker }
        candidate.speaker = speaker
        let train = pairs.filter { !$0.heldOut && candidate.recognizes(voices[$0.id] ?? []) }
        let fixes = train.flatMap { Set($0.fixes) }
        var aliases = Set<[String]>()
        var corrected = 0
        for pair in train.filter(\.corrected) + train.filter({ !$0.corrected }) {
            try checkStop()
            guard let recording = samples(pair.id) else { continue }
            let (text, timings) = try await dictation(recording)
            let wanted = pair.corrected ? Set(pair.fixes.map(\.heard)) : aliases
            let observations = try observe(recording, text: text, timings: timings, aliases: wanted)
            if pair.corrected { corrected += 1 } else { candidate.protect(observations) }
            for fix in pair.fixes {
                let hits = observations.filter { $0.heard == fix.heard }
                guard hits.count == 1, let hit = hits.first,
                      fix.reviewed || fixes.filter({ $0.heard == fix.heard && $0.word == fix.word }).count >= 2 else { continue }
                // shortcut: cap cosine distance for sparse examples, recalibrate on more reviewed recordings.
                candidate.examples.append(.init(id: pair.id, heard: fix.heard, word: fix.word, vector: hit.vector, radius: 0.35))
                aliases.insert(fix.heard)
            }
            let reference = normalizedWords(pair.target)
            let before = wordEditDistance(reference, normalizedWords(text))
            for rate in SpeechProfile.rates {
                try checkStop()
                if let retry = try await alternative(recording, text, timings, rate: rate) {
                    let saved = before - wordEditDistance(reference, normalizedWords(retry.text))
                    trials.append(.init(rate: rate, margin: retry.margin, saved: saved, corrected: pair.corrected))
                }
            }
            trained += 1
        }
        candidate.retry = SpeechProfile.bestRetry(trials)
        aliases.formUnion(current.examples.map(\.heard))
        var testedSpeaker = false
        for pair in pairs where pair.heldOut {
            try checkStop()
            guard let recording = samples(pair.id) else { continue }
            let (text, timings) = try await dictation(recording)
            let observations = try observe(recording, text: text, timings: timings, aliases: aliases)
            let reference = normalizedWords(pair.target)
            let voice = try await voiceprint(recording)
            if !pair.corrected && candidate.recognizes(voice) { testedSpeaker = true }
            let before = current.recognizes(voice) ? try await personalized(recording, text, timings, observations, current) : text
            let after = candidate.recognizes(voice) ? try await personalized(recording, text, timings, observations, candidate) : text
            validation.score(corrected: pair.corrected, before: wordEditDistance(reference, normalizedWords(before)),
                             after: wordEditDistance(reference, normalizedWords(after)))
        }
        try checkStop()
        guard version == vocabularyVersion else { throw TrainingError.vocabularyChanged }
        guard corrected > 0, validation.corrected > 0, testedSpeaker else { throw TrainingError.noSpeaker }
        return Training(candidate: candidate, trained: trained, validation: validation)
    }

    public enum TrainingError: Error { case noSpeaker, vocabularyChanged }

    public func prepareSpeaker() async throws {
        if speakerModels == nil { speakerModels = try await OfflineDiarizerModels.load() }
    }

    /// Reuse the same 16 kHz voice embedding as meeting identification, without enrollment
    /// or looking up any named speakers. A very short clip can't establish identity.
    private func voiceprint(_ samples: [Float]) async throws -> [Float] {
        guard samples.count >= 16_000 else { return [] }
        try await prepareSpeaker()
        guard let speakerModels else { return [] }
        let manager = OfflineDiarizerManager()
        manager.initialize(models: speakerModels)
        let prints = try await manager.embedSpans(audioSource: ArrayAudioSampleSource(samples: samples),
                                                 spans: [0..<min(10, Double(samples.count) / 16_000)])
        return prints.first ?? []
    }

    public func transcribe(_ samples: [Float], profile: SpeechProfile) async throws -> String {
        let (text, timings) = try await dictation(samples)
        do {
            let observations = try observe(samples, text: text, timings: timings, aliases: Set(profile.examples.map(\.heard)))
            guard !observations.isEmpty || (profile.retry != nil && timings.contains { $0.confidence < Listening.doubtful }),
                  profile.recognizes(try await voiceprint(samples)) else { return text }
            return try await personalized(samples, text, timings, observations, profile)
        } catch { return text }
    }

    private func personalized(_ samples: [Float], _ text: String, _ timings: [TokenTiming],
                              _ observations: [SpeechProfile.Observation], _ profile: SpeechProfile) async throws -> String {
        let matched = profile.applying(to: text, observations: observations)
        guard matched == text, let retry = profile.retry,
              let other = try await alternative(samples, text, timings, rate: retry.rate),
              other.margin >= retry.margin else { return matched }
        return other.text
    }

    /// Only reconsider an uncertain decode. Limit changes to a small part of the utterance.
    private func alternative(_ samples: [Float], _ text: String, _ timings: [TokenTiming], rate: Float) async throws -> (text: String, margin: Float)? {
        guard timings.contains(where: { $0.confidence < Listening.doubtful }), samples.count > 1,
              SpeechProfile.rates.contains(rate) else { return nil }
        let count = Int(Float(samples.count - 1) / rate)
        let positions = vDSP.ramp(withInitialValue: Float(0), increment: rate, count: count)
        var shifted = [Float](repeating: 0, count: count)
        vDSP_vlint(samples, positions, 1, &shifted, 1, vDSP_Length(count), vDSP_Length(samples.count))
        let (other, tokens) = try await dictation(shifted)
        guard !tokens.isEmpty, !other.isEmpty else { return nil }
        func confidence(_ tokens: [TokenTiming]) -> Float { tokens.reduce(0) { $0 + $1.confidence } / Float(tokens.count) }
        let margin = confidence(tokens) - confidence(timings)
        guard margin > 0 else { return nil }
        let words = normalizedWords(text)
        let distance = wordEditDistance(words, normalizedWords(other))
        guard distance > 0, distance <= max(1, words.count / 5) else { return nil }
        return (other, margin)
    }

    private static func keys(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
    }

    private func observe(_ samples: [Float], text: String, timings: [TokenTiming], aliases: Set<[String]>) throws -> [SpeechProfile.Observation] {
        guard !aliases.isEmpty else { return [] }
        let keys = Self.keys(text)
        let words = buildWordTimings(from: timings)
        // Boosting may have merged words. Never use timestamps from a different alignment.
        guard words.count == keys.count else { return [] }
        var observations: [SpeechProfile.Observation] = []
        for i in keys.indices {
            for alias in aliases where !alias.isEmpty && keys[i...].starts(with: alias) {
                let range = i..<(i + alias.count)
                guard Self.keys(words[range].map(\.word).joined(separator: " ")) == alias else { continue }
                if let vector = try embedding(samples, from: words[i].startTime, to: words[range.upperBound - 1].endTime) {
                    observations.append(.init(range: range, heard: alias, vector: vector))
                }
            }
        }
        return observations
    }

    /// Fluid's pinned encoder takes fifteen seconds and returns one 1024-wide vector every 80 ms.
    /// Use the same local context for a word whether it comes early or late in a long dictation.
    private func embedding(_ samples: [Float], from start: Double, to end: Double) throws -> [Float]? {
        guard let models, let encoder = models.encoder, start >= 0, end >= start, end <= Double(samples.count) / 16_000 + 0.2 else { return nil }
        let offset = max(0, Int(start / 0.08) - 24) * 1280
        let length = min(240_000, samples.count - offset)
        guard length > 0 else { return nil }
        let audio = try MLMultiArray(shape: [1, 240000], dataType: .float32)
        audio.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            buffer.initialize(repeating: 0)
            _ = buffer.update(from: samples[offset..<(offset + length)])
        }
        let count = try MLMultiArray(shape: [1], dataType: .int32)
        count[0] = NSNumber(value: length)
        let input = try MLDictionaryFeatureProvider(dictionary: ["audio_signal": audio, "audio_length": count])
        let mel = try models.preprocessor.prediction(from: input)
        let output = try encoder.prediction(from: mel)
        guard let frames = output.featureValue(for: "encoder")?.multiArrayValue, frames.shape == [1, 1024, 188],
              let valid = output.featureValue(for: "encoder_length")?.multiArrayValue?[0].intValue else { return nil }
        let lo = max(0, Int(start / 0.08) - offset / 1280)
        let hi = min(188, valid, max(lo + 1, Int(ceil(end / 0.08)) - offset / 1280))
        guard lo < hi else { return nil }
        var vector = [Float](repeating: 0, count: 1024)
        frames.withUnsafeBufferPointer(ofType: Float.self) { values in
            let stride = frames.strides.map(\.intValue)
            for channel in vector.indices {
                for t in lo..<hi { vector[channel] += values[channel * stride[1] + t * stride[2]] }
            }
        }
        return vector
    }
}
