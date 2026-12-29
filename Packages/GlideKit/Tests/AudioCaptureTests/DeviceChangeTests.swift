import AVFoundation
import Testing
@testable import AudioCapture

/// Real engines that render by hand, so they start and stop without a microphone.
private final class Engines: @unchecked Sendable {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private let lock = NSLock()
    private var made: [AVAudioEngine] = []
    private var microphone = true

    var count: Int { lock.withLock { made.count } }
    var latest: AVAudioEngine { lock.withLock { made.last! } }
    /// Whether engines made from now on have an input that can start.
    func plugIn(_ on: Bool) { lock.withLock { microphone = on } }

    func make() -> AVAudioEngine {
        let engine = AVAudioEngine()
        try! engine.enableManualRenderingMode(.offline, format: Self.format, maximumFrameCount: 1024)
        lock.withLock {
            if microphone {
                _ = engine.inputNode.setManualRenderingInputPCMFormat(Self.format) { _ in nil }
                engine.connect(engine.inputNode, to: engine.mainMixerNode, format: Self.format)
            } else {
                Self.mismatch(engine)
            }
            made.append(engine)
        }
        return engine
    }

    /// The device now runs at another rate, which the engine's own nodes don't follow. macOS stops the engine first.
    func makeLatestStale() {
        latest.stop()
        latest.disconnectNodeOutput(latest.inputNode)
        Self.mismatch(latest)
    }

    /// Makes the engine refuse to start, as its input no longer matches its format.
    private static func mismatch(_ engine: AVAudioEngine) {
        let changed = engine.inputNode.setManualRenderingInputPCMFormat(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!) { _ in nil }
        precondition(changed, "an engine that's ready to start refuses another format")
    }

    /// Reports a device change the way the engine does: from another queue, having stopped itself if the hardware changed.
    func reportChange(stopping: Bool = true) async {
        let engine = latest
        if stopping { engine.stop() }
        await Task.detached { NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine) }.value
    }
}

@Suite struct DeviceChangeTests {
    private let engines = Engines()
    private let recorder: AudioRecorder

    init() { recorder = AudioRecorder(makeEngine: engines.make) }

    private func say(_ value: Float) {
        let buffer = AVAudioPCMBuffer(pcmFormat: Engines.format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        for i in 0..<1024 { buffer.floatChannelData![0][i] = value }
        recorder.consume(buffer)
    }

    private func runs(within seconds: Double) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !recorder.isRunning, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return recorder.isRunning
    }

    @Test func keepsRecordingAcrossADeviceChange() async throws {
        try recorder.start()
        say(0.25)
        let beforeChange = recorder.samples(from: 0)
        await engines.reportChange()
        #expect(try await runs(within: 5))
        say(0.5)
        let samples = recorder.stop()
        #expect(samples.starts(with: beforeChange))
        #expect(samples.count == 2048)
        #expect(samples.first == 0.25 && samples.last == 0.5)
        #expect(!recorder.isRunning)
    }

    @Test func givesWhatWasRecordedSoFar() throws {
        try recorder.start()
        say(0.25)
        #expect(recorder.samples(from: 0) == [Float](repeating: 0.25, count: 1024))
        say(0.5)
        #expect(recorder.samples(from: 1024) == [Float](repeating: 0.5, count: 1024))
        #expect(recorder.samples(from: 4096).isEmpty)
        #expect(recorder.stop().count == 2048)
        try recorder.start()
        #expect(recorder.samples(from: 0).isEmpty)
        _ = recorder.stop()
    }

    /// Choosing a device makes the engine report a change just after it starts.
    @Test func leavesARunningEngineAlone() async throws {
        try recorder.start()
        await engines.reportChange(stopping: false)
        #expect(recorder.isRunning)
        #expect(engines.count == 1)
        _ = recorder.stop()
    }

    @Test func aDeviceChangeNeverRestartsAStoppedRecording() async throws {
        try recorder.start()
        // Reported just before stopping, so the restart races it, and again just after.
        await engines.reportChange()
        _ = recorder.stop()
        await engines.reportChange()
        #expect(try await !runs(within: 0.7))
    }

    @Test func keepsWhatWasSaidWhileNoMicrophoneWorks() async throws {
        try recorder.start()
        say(0.25)
        engines.plugIn(false)
        await engines.reportChange()
        #expect(try await !runs(within: 0.3))
        engines.plugIn(true)
        #expect(try await runs(within: 5), "picks up the microphone once there is one")
        engines.plugIn(false)
        await engines.reportChange()
        #expect(recorder.stop().count == 1024)
        engines.plugIn(true)
        #expect(try await !runs(within: 0.7), "a pending retry must not turn the microphone back on")
    }

    /// AirPods connecting between two dictations.
    @Test func startsAfterTheKeptEngineWentStale() async throws {
        try recorder.start()
        _ = recorder.stop()
        try recorder.start()
        _ = recorder.stop()
        #expect(engines.count == 1)
        #expect(!recorder.isRunning)  // also waits until it's ready for the next start
        engines.makeLatestStale()
        await engines.reportChange()
        try recorder.start()
        #expect(recorder.isRunning)
        #expect(engines.count == 2)
        _ = recorder.stop()
    }

    @Test func isOffWhileReadyToStart() throws {
        recorder.prepare()
        #expect(!recorder.isRunning)
        try recorder.start()
        #expect(recorder.isRunning)
        _ = recorder.stop()
        #expect(!recorder.isRunning)
        #expect(engines.count == 1, "making another engine delays the start")
    }

    /// The key press starts it, then the main thread asks again once it's free.
    @Test func startingAgainKeepsWhatWasSaid() throws {
        recorder.start { Issue.record($0) }
        #expect(recorder.isRunning)
        say(0.25)
        recorder.start { Issue.record($0) }
        try recorder.start()
        say(0.5)
        #expect(recorder.stop().count == 2048)
        #expect(!recorder.isRunning)
    }

    @Test func reportsAMicrophoneThatWontStart() async {
        engines.plugIn(false)
        await withCheckedContinuation { failed in recorder.start { _ in failed.resume() } }
        #expect(!recorder.isRunning)
    }

    @MainActor @Test func aStoppedRecordingReportsNoFailure() async {
        engines.plugIn(false)
        recorder.start { _ in Issue.record("The first recording was already over") }
        _ = recorder.stop()
        engines.plugIn(true)
        recorder.start { Issue.record($0) }
        #expect(recorder.isRunning)
        await Task { @MainActor in }.value  // runs after any report waiting for the main actor
        _ = recorder.stop()
    }

    @Test func failsToStartWithNoMicrophone() {
        engines.plugIn(false)
        #expect(throws: (any Error).self) { try recorder.start() }
        #expect(!recorder.isRunning)
    }
}
