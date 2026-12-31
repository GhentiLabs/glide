import CoreML
import FluidAudio
import Foundation
import Testing
import os
@testable import Recognizer

@Suite struct EarlyWindowsTests {
    private let encoder = Encoder()
    private let recognizer = SpeechRecognizer()

    init() async throws {
        try await recognizer.use(AsrModels(
            encoder: encoder, preprocessor: LoudnessPreprocessor(), decoder: Decoder(), joint: WordPerLoudFrameJoint(), configuration: .init(),
            vocabulary: Dictionary(uniqueKeysWithValues: (1...1000).map { ($0, "▁w\($0)") }), version: .ultra))
    }

    private func windowsDecoded(_ work: () async throws -> Void) async rethrows -> Int {
        let before = encoder.calls
        try await work()
        return encoder.calls - before
    }

    private func expectSameTranscription(_ actual: ASRResult, _ expected: ASRResult) throws {
        #expect(actual.text == expected.text)
        let tokens = try #require(actual.tokenTimings)
        let reference = try #require(expected.tokenTimings)
        #expect(!reference.isEmpty)
        #expect(tokens.map(\.tokenId) == reference.map(\.tokenId))
        #expect(tokens.map(\.startTime) == reference.map(\.startTime))
        #expect(tokens.map(\.endTime) == reference.map(\.endTime))
        #expect(tokens.map(\.confidence) == reference.map(\.confidence))
    }

    private func windowsReusedExactly(by early: EarlyWindows, in recording: [Float]) async throws -> Int {
        var expected: ASRResult?, actual: ASRResult?
        let all = try await windowsDecoded { expected = try await recognizer.decode(recording).0 }
        let rest = try await windowsDecoded { actual = try await recognizer.decode(recording, early: early).0 }
        try expectSameTranscription(#require(actual), #require(expected))
        return all - rest
    }

    private func expectFullReuse(of recording: [Float], by early: EarlyWindows, matching expected: ASRResult) async throws {
        let before = encoder.calls
        #expect(await recognizer.transcribe(unfinished: recording, into: early) == expected.text)
        let after = encoder.calls
        #expect(after > before)
        let actual = try await recognizer.decode(recording, early: early).0
        #expect(encoder.calls == after)
        try expectSameTranscription(actual, expected)
    }

    @Test func hearsTheTextSoFarDecodingOnlyNewAndChangedWindows() async throws {
        let recording = wordsOfDifferentLoudness(seconds: 60), early = EarlyWindows()
        for seconds in stride(from: 16, through: 60, by: 2) {
            let samples = Array(recording.prefix(seconds * 16_000))
            var text: String?
            #expect(await windowsDecoded { text = await recognizer.transcribe(unfinished: samples, into: early) } <= 3)
            #expect(try await recognizer.decode(samples).0.text == text)
        }
        #expect(try await windowsReusedExactly(by: early, in: recording) == 5)
    }

    @Test func repairsAGapInAReusedWindow() async throws {
        let recording = wordsOfDifferentLoudness(seconds: 20), early = EarlyWindows()
        encoder.omittedFrames = 40..<60
        let expected = try await recognizer.decode(recording).0
        let plannedWindows = 2
        #expect(encoder.calls > plannedWindows)
        #expect(expected.text.contains("w359 w396 w433 w470 w507 w544"))

        try await expectFullReuse(of: recording, by: early, matching: expected)
    }

    @Test(arguments: [(239_999, 0), (240_000, 0), (240_001, 2)])
    func startsPastFifteenSeconds(samples: Int, windows: Int) async throws {
        let recording = Array(wordsOfDifferentLoudness(seconds: 16).prefix(samples)), early = EarlyWindows()
        #expect(await windowsDecoded { _ = await recognizer.transcribe(unfinished: recording, into: early) } == windows)
        #expect(try await windowsReusedExactly(by: early, in: recording) == windows)
    }

    @Test func decodesAWindowAgainWhenItsSoundChanged() async throws {
        var recording = wordsOfDifferentLoudness(seconds: 28)
        let early = EarlyWindows()
        #expect(await windowsDecoded { _ = await recognizer.transcribe(unfinished: recording, into: early) } == 3)
        recording[0] += 0.001
        #expect(try await windowsReusedExactly(by: early, in: recording) == 2)
    }

    @Test func reencodesOnlyWhenALearnedWordFitsItsContext() async throws {
        let recording = Array(wordsOfDifferentLoudness(seconds: 1).prefix(12_800))
        var text = ""
        let base = try await windowsDecoded { text = try await recognizer.decode(recording).0.text }
        let words = text.split(separator: " ").map(String.init)
        try #require(words.count >= 2)
        var profile = SpeechProfile()
        profile.examples = [.init(id: UUID(), heard: [words[0]], word: "Tern", vector: [1], radius: 0.35,
                                  context: .init(before: nil, after: "model"))]
        #expect(try await windowsDecoded { _ = try await recognizer.transcribe(recording, profile: profile) } == base)

        profile.examples.append(.init(id: UUID(), heard: [words[0]], word: "Tern", vector: [1], radius: 0.35,
                                      context: .init(before: nil, after: words[1])))
        #expect(try await windowsDecoded { _ = try await recognizer.transcribe(recording, profile: profile) } == base + 1)

        profile.examples = [.init(id: UUID(), heard: [words[1]], word: "Tern", vector: [1], radius: 0.35,
                                  context: .init(before: words[0], after: nil))]
        #expect(try await windowsDecoded { _ = try await recognizer.transcribe(recording, profile: profile) } == base + 1)
    }

    @Test func decodesAWindowAgainWhenLouderSpeechTurnsItsEndIntoAPause() async throws {
        let quiet = wordsOfDifferentLoudness(seconds: 10, hum: 0.002) + [Float](repeating: 0.002, count: 6 * 16_000)
        let early = EarlyWindows()
        let expected = try await recognizer.decode(quiet).0
        try await expectFullReuse(of: quiet, by: early, matching: expected)
        #expect(try await windowsReusedExactly(by: early, in: quiet + wordsOfDifferentLoudness(seconds: 40)) == 0)
    }

    @Test func cancellingStopsAtOnceAndKeepsNothing() async throws {
        let recording = wordsOfDifferentLoudness(seconds: 40), early = EarlyWindows()
        let (begin, start) = AsyncStream.makeStream(of: Void.self)
        let pass = Task {
            for await _ in begin { break }
            _ = await recognizer.transcribe(unfinished: recording, into: early)
        }
        encoder.onCall = { pass.cancel() }
        let decoded = await windowsDecoded {
            start.yield()
            await pass.value
        }
        #expect(decoded == 1)
        encoder.onCall = nil
        #expect(try await windowsReusedExactly(by: early, in: recording) == 0)
    }

    @Test func fillsUpBeforeAnyPassDecodesALongRecordingAgain() async throws {
        let recording = wordsOfDifferentLoudness(seconds: 1_280), early = EarlyWindows()
        var seconds = 1_200
        _ = await recognizer.transcribe(unfinished: Array(recording.prefix(seconds * 16_000)), into: early)
        while await !early.isFull, seconds < 1_280 {
            seconds += 8
            let samples = Array(recording.prefix(seconds * 16_000))
            #expect(await windowsDecoded { _ = await recognizer.transcribe(unfinished: samples, into: early) } <= 3)
        }
        #expect(seconds < 1_280)
        #expect(try await windowsReusedExactly(by: early, in: recording) == 95)
    }
}

private let ctcDirectory = CtcModels.defaultCacheDirectory()

@Suite(.enabled(if: CtcModels.modelsExist(at: ctcDirectory) &&
    FileManager.default.fileExists(atPath: ctcDirectory.appendingPathComponent("tokenizer.json").path)))
struct VocabularyDictationTests {
    @Test func correctsOnlyASimilarWord() async throws {
        let recognizer = SpeechRecognizer()
        try await recognizer.use(AsrModels(
            encoder: Encoder(), preprocessor: LoudnessPreprocessor(), decoder: Decoder(), joint: WordPerLoudFrameJoint(),
            configuration: .init(), vocabulary: [100: "▁Londen"], version: .ultra))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try MeetingTranscriptTests.speak([("Samantha", "London")], into: folder)
        var audio = try AudioConverter().resampleAudioFile(file)
        // The stand-in reads only the first sample of each frame. Give it one “Londen” while CTC hears “London”.
        let step = ASRConstants.samplesPerEncoderFrame
        for i in stride(from: 0, to: audio.count, by: step) { audio[i] = i == 4 * step ? 0.1 : 0 }

        try await recognizer.setVocabulary([.init(word: "Barcelona")])
        #expect(try await recognizer.dictation(audio).0 == "Londen")

        try await recognizer.setVocabulary([.init(word: "London")])
        #expect(try await recognizer.dictation(audio).0 == "London")
    }
}

private func wordsOfDifferentLoudness(seconds: Int, hum: Float = 0.01) -> [Float] {
    (0..<seconds * 16_000).map { i in
        let frame = i / ASRConstants.samplesPerEncoderFrame
        return frame % 5 == 2 ? Float(100 + (frame / 5 * 37) % 800) / 1000 : hum
    }
}

private func features(_ values: [String: MLMultiArray]) throws -> MLFeatureProvider {
    try MLDictionaryFeatureProvider(dictionary: values.mapValues { MLFeatureValue(multiArray: $0) })
}

private func scalar(_ value: Double, _ type: MLMultiArrayDataType) throws -> MLMultiArray {
    let array = try MLMultiArray(shape: [1, 1, 1], dataType: type)
    array[0] = NSNumber(value: value)
    return array
}

private class StandIn: MLModel, @unchecked Sendable {
    override var modelDescription: MLModelDescription { MLModelDescription() }

    /// What `prediction(from:options:) async` calls.
    override func __prediction(fromFeatures input: MLFeatureProvider, options: MLPredictionOptions,
                               completionHandler: @escaping (MLFeatureProvider?, (any Error)?) -> Void) {
        do { completionHandler(try prediction(from: input, options: options), nil) } catch { completionHandler(nil, error) }
    }
}

private final class LoudnessPreprocessor: StandIn, @unchecked Sendable {
    override func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let audio = input.featureValue(for: "audio_signal")!.multiArrayValue!, step = ASRConstants.samplesPerEncoderFrame
        let mel = try MLMultiArray(shape: [1, 1, 188], dataType: .float32)
        for frame in 0..<188 { mel[frame] = frame * step < audio.count ? audio[frame * step] : 0 }
        let length = input.featureValue(for: "audio_length")!.multiArrayValue![0].intValue
        return try features(["mel": mel, "mel_length": scalar(Double((length + step - 1) / step), .int32)])
    }
}

private final class Encoder: StandIn, @unchecked Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var calls: Int { count.withLock { $0 } }
    var onCall: (@Sendable () -> Void)?
    var omittedFrames = 0..<0

    override func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        count.withLock { $0 += 1 }
        onCall?()
        let mel = input.featureValue(for: "mel")!.multiArrayValue!
        let frames = try MLMultiArray(shape: [1, 1024, 188], dataType: .float32)
        frames.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in buffer.initialize(repeating: 0) }
        for frame in 0..<188 where !omittedFrames.contains(frame) { frames[frame] = mel[frame] }
        return try features(["encoder": frames, "encoder_length": input.featureValue(for: "mel_length")!.multiArrayValue!])
    }
}

private final class Decoder: StandIn, @unchecked Sendable {
    override func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let output = try MLMultiArray(shape: [1, 640, 1], dataType: .float32)
        return try features(["decoder": output, "h_out": input.featureValue(for: "h_in")!.multiArrayValue!, "c_out": input.featureValue(for: "c_in")!.multiArrayValue!])
    }
}

private final class WordPerLoudFrameJoint: StandIn, @unchecked Sendable {
    override func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let level = input.featureValue(for: "encoder_step")!.multiArrayValue![0].doubleValue
        return try features([
            "token_id": scalar(level < 0.05 ? 8192 : (level * 1000).rounded(), .int32),
            "token_prob": scalar(0.9, .float32), "duration": scalar(1, .int32),
        ])
    }
}
