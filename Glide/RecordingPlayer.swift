import AudioCapture
import AVFoundation
import GlideCore
import Learning
import Recognizer
import Store

/// Plays dictations' recordings, one at a time, and follows along in the text Glide wrote.
@MainActor @Observable
final class RecordingPlayer {
    /// The dictation playing now.
    private(set) var playing: UUID?
    /// The word being said, counted in the text Glide wrote.
    private(set) var word: Int?
    var slower = false { didSet { player?.rate = rate } }
    private var rate: Float { slower ? 0.7 : 1 }
    @ObservationIgnored private var player: AVAudioPlayer?
    /// When each word was said, kept once a recording has been listened to.
    @ObservationIgnored private var times: [UUID: [Range<TimeInterval>?]] = [:]
    @ObservationIgnored private let audio: AudioStore
    @ObservationIgnored private let recognizer: SpeechRecognizer

    init(audio: AudioStore, recognizer: SpeechRecognizer) { (self.audio, self.recognizer) = (audio, recognizer) }

    /// Plays the part of `record` the user changed, or stops it if it's the one playing.
    func toggle(_ record: DictationRecord) {
        if playing == record.id { stop() } else { play(record, words: record.changedWords) }
    }

    /// Plays `words` of the text Glide wrote with a little on either side, or everything. Everything is also what plays when
    /// the recording can't be matched to the text.
    func play(_ record: DictationRecord, words: Range<Int>? = nil) {
        stop()
        guard let data = audio.load(record.id), let player = try? AVAudioPlayer(data: data) else { return }
        (self.player, playing) = (player, record.id)
        player.enableRate = true
        player.rate = rate
        Task {
            if times[record.id] == nil {
                let heard = try? await Task.detached { [recognizer] in try await recognizer.words(in: Opus.decode(data)) }.value
                if let heard { times[record.id] = Labeller.times(of: record.refinedText, in: heard) }
            }
            guard self.player === player else { return }  // stopped while listening
            await follow(player, times[record.id] ?? [], words: words)
            if self.player === player { stop() }
        }
    }

    private func follow(_ player: AVAudioPlayer, _ times: [Range<TimeInterval>?], words: Range<Int>?) async {
        var end = TimeInterval.infinity
        if let words {
            let said = times[words.clamped(to: times.indices)].compactMap { $0 }
            if let first = said.first { player.currentTime = max(0, first.lowerBound - 0.6) }
            if let last = said.last, words.upperBound < times.count { end = last.upperBound + 0.4 }
        }
        guard player.play() else { return }
        while self.player === player, player.isPlaying, player.currentTime < end {
            let now = player.currentTime
            let said = times.lastIndex { $0.map { $0.lowerBound <= now } ?? false }
            if word != said { word = said }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    func stop() {
        player?.stop()
        (player, playing, word) = (nil, nil, nil)
    }
}

extension DictationRecord {
    /// From the first changed word to the last, in the text Glide wrote. Words that were only added count the ones beside them.
    var changedWords: Range<Int>? {
        let wording = diff.filter { $0.kind != .formatting }, spans = wording.isEmpty ? diff : wording
        guard let first = spans.map(\.pastedWords.lowerBound).min(), let last = spans.map(\.pastedWords.upperBound).max() else { return nil }
        return first < last ? first..<last : max(0, first - 1)..<last + 1
    }
}
