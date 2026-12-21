import Foundation
import FluidAudio
import GlideCore

/// Who spoke when in a recording, with FluidAudio's offline pipeline (pyannote segmentation, speaker embeddings, VBx
/// clustering). Its models, about 30 MB, download through FluidAudio on first use, as the vocabulary model does.
public enum SpeakerDiarizer {
    /// Loads the models for each call: a few seconds, against minutes of transcription, and nothing held between meetings.
    public static func turns(in url: URL) async throws -> [Meeting.Turn] {
        let manager = OfflineDiarizerManager()
        try await manager.prepareModels()
        let result = try await manager.process(url)
        return result.segments.map { Meeting.Turn($0.speakerId, Double($0.startTimeSeconds), Double($0.endTimeSeconds)) }
    }
}
