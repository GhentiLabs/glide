import FluidAudio

/// The parts of one recording transcribed before it ended. Any whose sound or settings differ at the end are transcribed again.
public actor EarlyWindows {
    static let fluidAudioMaximum = 32

    let cache = BatchWindowReuseContext(maximumEntries: fluidAudioMaximum)
    /// The recording has as many windows as FluidAudio keeps. With more, each pass would transcribe all of it again.
    public private(set) var isFull = false

    public init() {}

    func pass(_ transcribe: @Sendable () async throws -> String) async rethrows -> String {
        let before = await cache.statistics()
        let text = try await transcribe()
        let after = await cache.statistics()
        isFull = after.hits + after.misses - before.hits - before.misses >= Self.fluidAudioMaximum
        return text
    }
}
