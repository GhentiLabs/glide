import AudioCapture
import AVFoundation
import GlideCore
import Learning
import Recognizer
import Store

/// Plays dictations' recordings, one at a time, and follows along in the text Glide wrote.
@MainActor @Observable
final class RecordingPlayer {
    /// A recording that has been listened to.
    struct Track {
        var duration: TimeInterval
        /// How loud it is over its length, 0...1.
        var levels: [Float]
        /// When each word Glide wrote was said. Empty until the recognizer has listened, or if it can't.
        var times: [Range<TimeInterval>?] = []

        /// When `words` were said, or nil for an empty range or words the recording doesn't have.
        func time(of words: Range<Int>) -> Range<TimeInterval>? {
            let said = times[words.clamped(to: times.indices)].compactMap { $0 }
            guard let first = said.first, let last = said.last else { return nil }
            return first.lowerBound..<last.upperBound
        }

        /// What to play to hear `words`: a little on either side, and the words around an empty range.
        func span(of words: Range<Int>) -> Range<TimeInterval>? {
            let around = words.isEmpty ? max(0, words.lowerBound - 1)..<words.upperBound + 1 : words
            return time(of: around).map { max(0, $0.lowerBound - 0.5)..<min(duration, $0.upperBound + 0.35) }
        }
    }

    private(set) var tracks: [UUID: Track] = [:]
    /// The dictation playing now.
    private(set) var playing: UUID?
    /// The word being said, counted in the text Glide wrote.
    private(set) var word: Int?
    private(set) var position: TimeInterval = 0
    var slower = false { didSet { player?.rate = rate } }
    private var rate: Float { slower ? 0.7 : 1 }
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let audio: AudioStore
    @ObservationIgnored private let recognizer: SpeechRecognizer

    init(audio: AudioStore, recognizer: SpeechRecognizer) { (self.audio, self.recognizer) = (audio, recognizer) }

    /// Gets a recording's waveform, then its word times. Does nothing the second time.
    func load(_ record: DictationRecord) async {
        guard tracks[record.id]?.times.isEmpty ?? true else { return }
        let loaded = await Task.detached { [audio] () -> (samples: [Float], track: Track)? in
            guard let samples = audio.load(record.id).flatMap({ try? Opus.decode($0) }), !samples.isEmpty else { return nil }
            return (samples, Track(duration: Double(samples.count) / 16_000, levels: Self.levels(samples)))
        }.value
        guard let loaded else { return }
        if tracks[record.id] == nil { tracks[record.id] = loaded.track }
        guard let heard = try? await recognizer.words(in: loaded.samples) else { return }
        tracks[record.id]?.times = Labeller.times(of: record.refinedText, in: heard)
    }

    /// Plays the words `record`'s user changed, or stops it if it's the one playing.
    func toggle(_ record: DictationRecord) {
        if playing == record.id { stop() } else { Task { await play(record, words: record.changedWords) } }
    }

    /// Plays `words` of the text Glide wrote, or everything if the recording can't be matched to the text.
    func play(_ record: DictationRecord, words: Range<Int>?) async {
        stop()
        playing = record.id
        await load(record)
        guard playing == record.id, player == nil else { return }  // stopped or replaced while listening
        let span = words.flatMap { tracks[record.id]?.span(of: $0) }
        play(record, from: span?.lowerBound ?? 0, to: span?.upperBound ?? .infinity)
    }

    func play(_ record: DictationRecord, from start: TimeInterval, to end: TimeInterval = .infinity) {
        stop()
        guard let data = audio.load(record.id), let player = try? AVAudioPlayer(data: data) else { return }
        player.enableRate = true
        player.rate = rate
        player.currentTime = start
        guard player.play() else { return }
        (self.player, playing, position) = (player, record.id, start)
        Task {
            while self.player === player, player.isPlaying, player.currentTime < end {
                position = player.currentTime
                let said = tracks[record.id]?.times.lastIndex { $0.map { $0.lowerBound <= position } ?? false }
                if word != said { word = said }
                try? await Task.sleep(for: .milliseconds(33))
            }
            if self.player === player { stop() }
        }
    }

    func stop() {
        player?.stop()
        (player, playing, word) = (nil, nil, nil)
    }

    nonisolated private static func levels(_ samples: [Float], count: Int = 160) -> [Float] {
        let size = max(1, samples.count / count)
        let peaks = stride(from: 0, to: samples.count, by: size).prefix(count).map { start in
            samples[start..<min(samples.count, start + size)].reduce(Float(0)) { max($0, abs($1)) }
        }
        let loudest = max(peaks.max() ?? 0, 0.01)
        return peaks.map { $0 / loudest }
    }
}

extension DictationRecord {
    /// From the first changed word to the last, in the text Glide wrote.
    var changedWords: Range<Int>? {
        let wording = diff.filter { $0.kind != .formatting }, spans = wording.isEmpty ? diff : wording
        guard let first = spans.map(\.pastedWords.lowerBound).min(), let last = spans.map(\.pastedWords.upperBound).max() else { return nil }
        return first..<last
    }
}
