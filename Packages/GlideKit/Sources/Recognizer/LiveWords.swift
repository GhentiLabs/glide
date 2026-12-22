import GlideCore

/// A track's words while it's still being recorded. Later words change how earlier ones are heard, so the sound since the last
/// pause is read again each time, and a pause settles what came before it.
public struct LiveWords: Sendable {
    private static let rate = 16_000.0
    /// Read again at most this far back, in seconds. The model hears 15 at once.
    static let longest = 14.0
    static let pause = 0.7

    private var settled: [Meeting.Word] = []
    private var open: [Meeting.Word] = []
    /// The sound not settled yet, and when it starts.
    private(set) var audio: [Float] = []
    private var start = 0.0

    public init() {}

    public var words: [Meeting.Word] { settled + open }

    /// Adds what was recorded since the last time. `recognize` gives the words in some sound, timed from its start.
    public mutating func hear(_ samples: [Float], recognize: @Sendable ([Float]) async throws -> [Meeting.Word]) async rethrows {
        guard !samples.isEmpty else { return }
        audio += samples
        let end = start + Double(audio.count) / Self.rate
        let heard = try await recognize(audio).map { Meeting.Word($0.text, start + $0.start, start + $0.end) }
        // Whether the word at `i` is followed by a pause, or by so much more that it has to settle without one.
        func settles(_ i: Int) -> Bool {
            let next = i + 1 < heard.count ? heard[i + 1].start : end
            return next - heard[i].end >= Self.pause || (end - start > Self.longest && heard[i].end < end - 3)
        }
        if let last = heard.indices.last(where: settles) {
            settled += heard[...last]
            open = Array(heard[(last + 1)...])
            forget(before: last + 1 < heard.count ? (heard[last].end + heard[last + 1].start) / 2 : heard[last].end + Self.pause / 2)
        } else {
            open = heard
            // Nothing said: keep the last second, where a word may be starting.
            if heard.isEmpty { forget(before: end - 1) }
        }
    }

    private mutating func forget(before time: Double) {
        let count = min(max(0, Int((time - start) * Self.rate)), audio.count)
        audio.removeFirst(count)
        start += Double(count) / Self.rate
    }
}
