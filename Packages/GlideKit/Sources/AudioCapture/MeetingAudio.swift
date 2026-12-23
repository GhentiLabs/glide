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

    /// Takes the call out of the microphone's track, and returns the file that's left: a new recording in the old one's place, or
    /// the same one when it had no echo.
    public static func removeEcho(from mic: URL, of call: URL) throws -> URL {
        let mine = try AVAudioFile(forReading: mic), other = try AVAudioFile(forReading: call)
        func next(_ file: AVAudioFile) throws -> [Float] {
            guard file.framePosition < file.length else { return [] }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 160_000) else { throw NoSound() }
            try file.read(into: buffer)
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        func listen(_ echo: inout EchoRemover, _ keep: ([Float]) throws -> Void) throws {
            (mine.framePosition, other.framePosition) = (0, 0)
            while mine.framePosition < mine.length {
                try Task.checkCancellation()
                let samples = try next(mine)
                guard !samples.isEmpty else { break }
                try keep(echo.clean(mic: samples, call: try next(other), last: mine.framePosition >= mine.length))
            }
        }
        // It takes a few seconds of echo to recognize any, so the first time through is only for that.
        var echo = EchoRemover()
        try listen(&echo) { _ in }
        guard let delay = echo.delay else { return mic }

        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: mic, create: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cleaned = folder.appendingPathComponent("mic.caf")
        let output = try AVAudioFile(
            forWriting: cleaned,
            settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16],
            commonFormat: .pcmFormatFloat32, interleaved: false)
        echo = EchoRemover(delay: delay)
        try listen(&echo) { kept in
            guard !kept.isEmpty else { return }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(kept.count)) else { throw NoSound() }
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: kept, count: kept.count)
            try output.write(from: buffer)
        }
        output.close()
        let result = mic.deletingPathExtension().appendingPathExtension("caf")
        guard rename(cleaned.path, result.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return result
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
