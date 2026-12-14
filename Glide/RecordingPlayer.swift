import AVFoundation
import Store

/// Plays a dictation's recording, one at a time, so a doubted fix can be checked against what was actually said.
@MainActor @Observable
final class RecordingPlayer {
    /// The dictation playing now.
    private(set) var playing: UUID?
    @ObservationIgnored private var player: AVAudioPlayer?

    /// Plays `id`, or stops it if it's the one playing.
    func toggle(_ id: UUID, from audio: AudioStore) {
        let wasPlaying = playing == id
        stop()
        guard !wasPlaying, let data = audio.load(id), let player = try? AVAudioPlayer(data: data), player.play() else { return }
        (self.player, playing) = (player, id)
        // shortcut: a timer instead of AVAudioPlayerDelegate, which needs an NSObject; fine while playback can't pause.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(player.duration + 0.1))
            if self?.player === player { self?.stop() }
        }
    }

    func stop() {
        player?.stop()
        (player, playing) = (nil, nil)
    }
}
