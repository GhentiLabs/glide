import FluidAudio

/// The parts of one recording transcribed before it ended. Any whose sound or settings differ at the end are transcribed again.
public actor EarlyWindows {
    private static let glideWindowLimit = 96

    let cache = BatchWindowReuseContext(maximumEntries: glideWindowLimit)
    public private(set) var isFull = false

    public init() {}

    func pass(_ transcribe: @Sendable () async throws -> String) async rethrows -> String {
        let before = await cache.statistics()
        let text = try await transcribe()
        let after = await cache.statistics()
        isFull = after.hits + after.misses - before.hits - before.misses >= Self.glideWindowLimit
        return text
    }
}
