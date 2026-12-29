import FluidAudio

/// The parts of one recording transcribed before it ended. Any whose sound or settings differ at the end are transcribed again.
public struct EarlyWindows: Sendable {
    static let fluidAudioMaximum = 32

    let cache = BatchWindowReuseContext(maximumEntries: fluidAudioMaximum)

    public init() {}

    public var isFull: Bool {
        get async { await cache.statistics().entries == Self.fluidAudioMaximum }
    }
}

extension AsrManager {
    static func forFinishedWindows(_ models: AsrModels) async -> AsrManager {
        let manager = AsrManager(config: .init(parallelChunkConcurrency: 1), models: models)
        await manager.setWindowHandler { window in
            let onlyUnfinishedWindowLeft = window.index + 2 >= window.windowCount
            // FluidAudio calls this in the task that's transcribing, and has no other way to stop early.
            if onlyUnfinishedWindowLeft { withUnsafeCurrentTask { $0?.cancel() } }
        }
        return manager
    }
}
