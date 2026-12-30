@preconcurrency import AVFoundation
import Foundation
import FluidAudio
import GlideCore
import os

/// Fluid Speech Pro on Core ML, through FluidAudio's Parakeet v3 decoder.
public actor SpeechRecognizer: GlideCore.Recognizer {
    private var manager: AsrManager?
    private var earlyManager: AsrManager?
    private(set) var models: AsrModels?
    var speakerModels: OfflineDiarizerModels?
    private let directory: URL
    private static let log = Logger(subsystem: "com.ghentilabs.glide", category: "recognizer")
    /// A separate 110M CTC model that checks vocabulary words against the audio. Downloaded once the vocabulary has a word.
    private var ctcLoad: Task<CtcModels, Error>?
    private var boosting: VocabularyBoostingSession?
    private(set) var vocabularyVersion = 0
    private let isCommonWord: @Sendable (String) async -> Bool

    /// `isCommonWord` gets a lowercased word. The vocabulary never replaces one the model heard.
    public init(directory: URL = SpeechRecognizer.modelDirectory, isCommonWord: @escaping @Sendable (String) async -> Bool = { _ in false }) {
        self.directory = directory
        self.isCommonWord = isCommonWord
    }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard manager == nil else { return }
        if !FluidSpeechPro.model.isInstalled(at: directory) {
            // Downloading is most of the wait; loading for the Neural Engine takes the rest the first time.
            try await FluidSpeechPro.model.download(to: directory) { progress(0.95 * $0) }
        }
        // Same contract as Parakeet Ultra, which Fluid Speech Pro is built on: FluidAudio decodes it as v3.
        try await use(AsrModels.loadLocal(from: directory, version: .ultra))
    }

    func use(_ models: AsrModels) async throws {
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        earlyManager = AsrManager(config: .init(parallelChunkConcurrency: 1), models: models)
        self.manager = manager
        self.models = models
    }

    /// Boosts these words from the next dictation on. A word replaces what the model wrote only where the CTC model hears it.
    /// Dictation keeps working unboosted while the CTC model downloads, or if it fails to.
    public func setVocabulary(_ entries: [DictionaryEntry]) async throws {
        vocabularyVersion += 1
        let version = vocabularyVersion
        guard !entries.isEmpty else { return boosting = nil }
        let ctcModels = try await ctcModels()
        let terms = entries.map { CustomVocabularyTerm(text: $0.word, aliases: $0.heardAs.isEmpty ? nil : $0.heardAs) }
        // FluidAudio's defaults favour recall, and its rescue pass swaps in a term at 30% spelling similarity, so a learned
        // word replaced unrelated short words. In dictation a wrong swap costs more than a miss, so: no rescue pass, its
        // dictation similarity, and under half its default weight. With no weight at all, known names were mostly missed.
        let session = try await VocabularyBoostingSession(
            vocabulary: CustomVocabularyContext(terms: terms), ctcModels: ctcModels,
            config: .init(spotterRescueEnabled: false), thresholds: .init(cbw: 2, minSimilarity: 0.7))
        if version == vocabularyVersion { boosting = session }  // a newer list arrived while this one was building
    }

    /// One download however many callers arrive while it runs; a failed one is tried again with the next.
    func ctcModels() async throws -> CtcModels {
        let load = ctcLoad ?? Task { try await CtcModels.downloadAndLoad() }
        ctcLoad = load
        do { return try await load.value } catch {
            ctcLoad = nil
            throw error
        }
    }

    // shortcut: context.precedingText is ignored.
    public func transcribe(_ samples: [Float], context: RecognitionContext) async throws -> String {
        try await dictation(samples).0
    }

    func dictation(_ samples: [Float], early: EarlyWindows? = nil) async throws -> (String, [TokenTiming]) {
        let (result, audio) = try await decode(samples, early: early)
        let text = result.text, timings = result.tokenTimings ?? []
        guard let boosting else { return (text, timings) }
        // Started together so that the check doesn't delay the pass.
        async let pass = boosting.rescore(text: text, tokenTimings: timings, audioSamples: audio)
        guard boosting.hasCTCRescoringCandidates(text: text, tokenTimings: timings),
              let rescored = await pass, rescored.wasModified else { return (text, timings) }
        return (await Self.keepingCommonWords(of: text, in: rescored.text, isCommonWord: isCommonWord), timings)
    }

    /// `boosted` with every everyday word of `heard` that a vocabulary word took the place of put back: "code" stays "code" with
    /// "Codex" in the vocabulary. A capitalised word may be a misheard name, so it stays replaced.
    static func keepingCommonWords(
        of heard: String, in boosted: String, isCommonWord: @Sendable (String) async -> Bool
    ) async -> String {
        let a = heard.split(separator: " "), b = boosted.split(separator: " ")
        var removed: Set<Int> = [], inserted: Set<Int> = []
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        var out: [Substring] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            let from = (i, j)
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if (i, j) == from {
                out.append(b[j])
                (i, j) = (i + 1, j + 1)
                continue
            }
            let word = i - from.0 == 1 ? a[from.0].trimmingCharacters(in: .punctuationCharacters) : ""
            // The same word with the vocabulary's capitals ("linear" to "Linear") is what the user added it for.
            let isSame = b[from.1..<j].joined(separator: " ").trimmingCharacters(in: .punctuationCharacters).lowercased() == word
            let isCommon = if word.isEmpty || word != word.lowercased() || isSame { false } else { await isCommonWord(word) }
            out += isCommon ? a[from.0..<i] : b[from.1..<j]
        }
        return out.joined(separator: " ")
    }

    /// The model's own words, before boosting, and the audio it was given.
    func decode(_ samples: [Float], early: EarlyWindows? = nil) async throws -> (ASRResult, [Float]) {
        guard let manager else { throw SessionError.modelUnavailable }
        // Very short clips are padded with silence; FluidAudio rejects them otherwise.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
        let audio = samples.count < minimum ? samples + [Float](repeating: 0, count: minimum - samples.count) : samples
        return (try await decode(audio, with: manager, early: early), audio)
    }

    private func decode(_ audio: [Float], with manager: AsrManager, early: EarlyWindows?) async throws -> ASRResult {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(audio, decoderState: &state, reuse: early?.cache)
    }

    /// The model's own words so far, transcribing only windows that are new or changed. Nil if it failed, or the recording is too short to have windows.
    public func transcribe(unfinished samples: [Float], into early: EarlyWindows) async -> String? {
        guard let earlyManager, samples.count > ASRConstants.maxModelSamples else { return nil }
        do {
            return try await early.pass { try await decode(samples, with: earlyManager, early: early).text }
        } catch is CancellationError {
            return nil
        } catch {
            Self.log.error("early transcription failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

extension SpeechRecognizer {
    /// When each word of a dictation was said.
    public func words(in samples: [Float]) async throws -> [Meeting.Word] {
        buildWordTimings(from: try await decode(samples).0.tokenTimings ?? []).map { Meeting.Word($0.word, $0.startTime, $0.endTime) }
    }

    /// Every word in a recording, with its time. Long files are read from disk a piece at a time; one under a second has none.
    public func words(in url: URL) async throws -> [Meeting.Word] {
        guard let manager else { throw SessionError.modelUnavailable }
        guard try AVAudioFile(forReading: url).length >= 16_000 else { return [] }
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(url, decoderState: &state)
        return buildWordTimings(from: result.tokenTimings ?? []).map { Meeting.Word($0.word, $0.startTime, $0.endTime) }
    }
}

extension SpeechRecognizer {
    /// Where the model is stored on disk.
    public static var modelDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Glide/Models/fluid-speech-pro-coreml", isDirectory: true)
    }

    public static let modelName = "Fluid Speech Pro"
    public static let attribution = FluidSpeechPro.attribution
}
