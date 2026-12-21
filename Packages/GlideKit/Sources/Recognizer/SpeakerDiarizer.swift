import Foundation
import FluidAudio
import GlideCore

/// Who spoke when in a recording, with FluidAudio's offline pipeline (pyannote segmentation, speaker embeddings, VBx
/// clustering). Its models, about 30 MB, download through FluidAudio on first use, as the vocabulary model does.
public enum SpeakerDiarizer {
    /// The turns, and a voiceprint for each speaker label in them. Loads the models for each call: a few seconds, against
    /// minutes of transcription, and nothing held between meetings.
    ///
    /// `speakers` is how many people spoke, when the user has said the pipeline's own count was wrong. The pipeline can
    /// force a count, but does it by cutting the voices into that many even groups, which on a meeting one person
    /// dominates splits that person and gave 27% of speech to the wrong speaker, against 6% uncorrected. So the count is
    /// reached by how readily the clustering takes a voice as new instead: 4% on that meeting. The result has that many
    /// speakers or the fewest above it, since naming two speakers the same joins them and nothing joins them apart.
    public static func split(_ url: URL, speakers: Int? = nil) async throws -> (turns: [Meeting.Turn], prints: [String: [Float]]) {
        let manager = OfflineDiarizerManager()
        try await manager.prepareModels()
        guard let speakers else { return answer(try await manager.process(url)) }
        let (audio, _) = try AudioSourceFactory().makeDiskBackedSource(from: url, targetSampleRate: 16_000)
        defer { audio.cleanup() }
        // The models run once; only the clustering is repeated.
        let prepared = try await manager.prepare(audioSource: audio)
        let models = try await OfflineDiarizerModels.load(from: OfflineDiarizerModels.defaultModelsDirectory())
        let rank = { (count: Int) in count >= speakers ? (0, count) : (1, -count) }
        var best: (count: Int, result: DiarizationResult)?
        // The pipeline's own setting is 0.07; the nearest to it that gives the count wins.
        for readiness in [0.07, 0.09, 0.05, 0.11, 0.13, 0.03, 0.16, 0.2, 0.25] {
            var config = OfflineDiarizerConfig()
            config.clustering.warmStartFa = readiness
            let clusterer = OfflineDiarizerManager(config: config)
            clusterer.initialize(models: models)
            let result = try clusterer.cluster(prepared)
            let count = Set(result.segments.map(\.speakerId)).count
            if best.map({ rank(count) < rank($0.count) }) ?? true { best = (count, result) }
            if count == speakers { break }
        }
        return answer(best!.result)
    }

    private static func answer(_ result: DiarizationResult) -> (turns: [Meeting.Turn], prints: [String: [Float]]) {
        (result.segments.map { Meeting.Turn($0.speakerId, Double($0.startTimeSeconds), Double($0.endTimeSeconds)) }, result.speakerDatabase ?? [:])
    }

    /// One voiceprint for the stretches of a recording that one person speaks, of the same kind `split` returns.
    /// Nil when they add up to under a second, too little to tell a voice by.
    public static func voiceprint(in url: URL, spans: [Range<TimeInterval>]) async throws -> [Float]? {
        guard spans.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= 1 else { return nil }
        let manager = OfflineDiarizerManager()
        try await manager.prepareModels()
        let (audio, _) = try AudioSourceFactory().makeDiskBackedSource(from: url, targetSampleRate: 16_000)
        defer { audio.cleanup() }
        return SpeakerUtilities.averageEmbeddings(try await manager.embedSpans(audioSource: audio, spans: spans))
    }
}
