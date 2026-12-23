@preconcurrency import AVFoundation

/// Glide's four sound cues, synthesized so there are no audio files to ship.
public final class Cues: @unchecked Sendable {
    public enum Cue: CaseIterable, Sendable { case start, stop, cancel, learned }

    /// Set false to mute every cue.
    public var enabled = true

    /// Opening the speaker takes a while, and the bar mustn't wait for it. The properties below are used only here.
    private let queue = DispatchQueue(label: "Glide cues", qos: .userInteractive)
    private let engine: AVAudioEngine
    private let finished: AVAudioPlayerNodeCompletionCallbackType
    /// Counts cues, so one cut off by the next doesn't close the speaker on it.
    private var played = 0
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private lazy var buffers: [Cue: AVAudioPCMBuffer] = Dictionary(
        uniqueKeysWithValues: Cue.allCases.map { ($0, render($0)) })

    var isRunning: Bool { queue.sync { engine.isRunning } }

    public convenience init() { self.init(engine: AVAudioEngine()) }

    /// An engine rendered by hand never reports a cue as played back.
    init(engine: AVAudioEngine, finished: AVAudioPlayerNodeCompletionCallbackType = .dataPlayedBack) {
        (self.engine, self.finished) = (engine, finished)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    public func play(_ cue: Cue) {
        guard enabled else { return }
        queue.async { [self] in
            // Playing on a stopped engine raises an uncatchable exception.
            guard let buffer = buffers[cue], engine.isRunning || (try? engine.start()) != nil else { return }
            played += 1
            player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionCallbackType: finished) { [self, played] _ in
                queue.async { self.close(after: played) }
            }
            player.play()
        }
    }

    /// An open speaker uses power and keeps the Mac from going to sleep.
    private func close(after cue: Int) {
        guard cue == played else { return }
        player.stop()
        engine.stop()
    }

    /// Notes as (frequency, start, length) in Hz and seconds.
    private func notes(_ cue: Cue) -> [(Double, Double, Double)] {
        switch cue {
        case .start: [(784, 0, 0.09), (1047, 0.06, 0.12)]
        case .stop: [(1047, 0, 0.08), (784, 0.05, 0.12)]
        case .cancel: [(440, 0, 0.16)]
        case .learned: [(784, 0, 0.1), (988, 0.05, 0.1), (1175, 0.1, 0.18)]
        }
    }

    private func render(_ cue: Cue) -> AVAudioPCMBuffer {
        let notes = notes(cue)
        let length = notes.map { $0.1 + $0.2 }.max()! + 0.02
        let frames = AVAudioFrameCount(length * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let out = buffer.floatChannelData![0]
        for i in 0..<Int(frames) {
            let t = Double(i) / format.sampleRate
            var sample = 0.0
            for (frequency, start, duration) in notes where t >= start && t < start + duration {
                let local = t - start
                let envelope = min(local / 0.005, 1) * exp(-local / (duration / 3))  // 5 ms attack, soft decay
                sample += sin(2 * .pi * frequency * local) * envelope
            }
            out[i] = Float(sample * (cue == .cancel ? 0.12 : 0.16))
        }
        return buffer
    }
}
