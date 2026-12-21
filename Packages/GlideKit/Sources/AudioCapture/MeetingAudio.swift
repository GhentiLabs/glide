@preconcurrency import AVFoundation

/// Getting a meeting's audio into the form Glide transcribes, and into the form it keeps.
public enum MeetingAudio {
    public struct NoSound: LocalizedError {
        public init() {}
        public var errorDescription: String? { "Glide found no sound it can read in that file." }
    }

    /// The sound of any audio or video file macOS can read, as the 16 kHz mono file a recording is.
    public static func convert(_ source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw NoSound() }
        let reader = try AVAssetReader(asset: asset)
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? NoSound() }
        let file = try AVAudioFile(forWriting: destination, settings: pcm, commonFormat: .pcmFormatInt16, interleaved: true)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try sample.withAudioBufferList { list, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, bufferListNoCopy: list.unsafePointer) else { return }
                try file.write(from: buffer)
            }
        }
        guard reader.status == .completed, file.length > 0 else { throw reader.error ?? NoSound() }
    }

    /// A recording as AAC beside it, about 15 MB an hour against 115, for keeping once the transcript is made.
    public static func compress(_ source: URL) throws -> URL {
        let input = try AVAudioFile(forReading: source)
        let destination = source.deletingPathExtension().appendingPathExtension("m4a")
        let output = try AVAudioFile(
            forWriting: destination,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: input.fileFormat.sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 160_000) else { throw NoSound() }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try output.write(from: buffer)
        }
        output.close()
        return destination
    }
}
