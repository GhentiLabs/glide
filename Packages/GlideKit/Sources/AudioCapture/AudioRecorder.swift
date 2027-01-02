@preconcurrency import AVFoundation
import Synchronization
import os

/// Records the default microphone as 16 kHz mono Float32.
public final class AudioRecorder: @unchecked Sendable {
    public static let sampleRate = 16_000.0
    private static let log = Logger(subsystem: "com.ghentilabs.glide", category: "microphone")

    private static let outFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    /// Runs every start, stop and restart. Never the queue a device change is reported on: tearing the engine down there can deadlock.
    private let control = DispatchQueue(label: "Glide microphone", qos: .userInteractive)
    // The properties down to `lock` are used only on `control`.
    private let makeEngine: () -> AVAudioEngine
    /// Kept between recordings, since making one delays the start by a sixth of a second.
    private var engine: AVAudioEngine?
    private var recording = false
    private var chosenMicrophone: String?
    /// The device `engine` was told to use; nil follows the system default.
    private var device: AudioDeviceID?
    /// The microphone as it was when `engine` was set up. Starting after it changed could raise an uncatchable exception.
    private var setUpFor: Input?
    /// Set while `engine` is set up, so starting it is all that's left to do.
    private var deviceChange: NSObjectProtocol?
    private var buffers: InputBuffers?
    private var samples: [Float] = []
    private var converter: AVAudioConverter?

    private let lock = NSLock()
    private var stops = 0
    private var pickedMicrophone: String?
    /// Called on the recorder queue with the RMS of each buffer.
    public var onLevel: (@Sendable (Float) -> Void)?

    public convenience init() { self.init(makeEngine: AVAudioEngine.init) }

    init(makeEngine: @escaping () -> AVAudioEngine) { self.makeEngine = makeEngine }

    var isRunning: Bool { control.sync { engine?.isRunning ?? false } }

    public static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Without this the microphone delivers silence rather than an error.
    public static var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    /// The microphone to record from, by Core Audio UID; nil follows the system default.
    public var microphoneID: String? {
        get { lock.withLock { pickedMicrophone } }
        set { lock.withLock { pickedMicrophone = newValue } }
    }

    public var deviceName: String {
        (microphoneID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio))?.localizedName ?? "none"
    }

    public static var microphones: [Microphone] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.filter { !$0.localizedName.hasPrefix("CADefaultDeviceAggregate") }  // what an app recording the default device makes for itself
            .map { Microphone(id: $0.uniqueID, name: $0.localizedName, transport: UInt32(bitPattern: $0.transportType)) }
    }

    /// The one macOS has picked in Sound settings.
    public static var defaultName: String? { AVCaptureDevice.default(for: .audio)?.localizedName }

    /// A microphone was connected or disconnected.
    public static var changes: AsyncStream<Void> {
        AsyncStream { stream in
            let tokens = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in stream.yield() }
            }
            nonisolated(unsafe) let observers = tokens
            stream.onTermination = { _ in observers.forEach(NotificationCenter.default.removeObserver) }
        }
    }

    public func start() throws { try control.sync { try begin() } }

    /// Starts without making the caller wait. Every start does nothing when it's already recording.
    /// `onFailure` isn't called once `stop` has been.
    public func start(onFailure: @escaping @MainActor (any Error) -> Void) {
        let stopsBefore = lock.withLock { stops }
        control.async { [self] in
            do { try begin() } catch {
                Task { @MainActor in
                    guard lock.withLock({ stops }) == stopsBefore else {
                        return Self.log.error("ignored a late microphone failure: \(error.localizedDescription, privacy: .public)")
                    }
                    onFailure(error)
                }
            }
        }
    }

    /// Does the slow part of the next start now. The microphone stays off. Needs permission, or macOS asks for it.
    public func prepare() {
        control.async { [self] in
            guard !recording else { return }
            chosenMicrophone = microphoneID
            try? setUp()
        }
    }

    private func begin() throws {
        guard !recording else { return }
        samples.removeAll(keepingCapacity: true)
        converter?.reset()
        chosenMicrophone = microphoneID
        // A kept engine can hold on to a format from before a device change and fail; the second try makes a new one.
        do { try open() } catch { try open() }
        recording = true
    }

    public func samples(from index: Int) -> [Float] { control.sync { Array(samples.dropFirst(index)) } }

    /// Stops and returns everything recorded since `start`.
    public func stop() -> [Float] {
        lock.withLock { stops += 1 }
        return control.sync {
            recording = false
            engine?.stop()
            buffers?.drain()
            control.async { [self] in if !recording, deviceChange != nil { engine?.prepare() } }
            return samples
        }
    }

    private func open() throws {
        try setUp()
        do { try engine?.start() } catch {
            discardEngine()
            throw error
        }
    }

    /// Everything but starting, for the chosen microphone, or the default one if it's gone. Does nothing if that's done.
    private func setUp() throws {
        let chosen = chosenMicrophone.flatMap(Self.deviceID)
        let current = Self.input(chosen)
        if deviceChange != nil, chosen == device, current == setUpFor { return }
        discardEngine()
        let engine = makeEngine()
        let input = engine.inputNode
        if var chosen, let unit = input.audioUnit {
            AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &chosen,
                UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        self.engine = engine
        (device, setUpFor) = (chosen, current)
        do {
            let format = input.outputFormat(forBus: 0)
            guard input.inputFormat(forBus: 0).sampleRate == format.sampleRate,
                  let converter = AVAudioConverter(from: format, to: Self.outFormat) else {
                throw CocoaError(.featureUnsupported)
            }
            self.converter = converter
            let capacity = input.auAudioUnit.maximumFramesToRender
            let buffers = try InputBuffers(format: format, capacity: capacity, queue: control) { [weak self] buffer in
                self?.consume(buffer)
            }
            self.buffers = buffers
            let sink = AVAudioSinkNode { _, frames, data in buffers.receive(frames, data) }
            engine.attach(sink)
            engine.connect(input, to: sink, format: nil)
            deviceChange = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self, control] _ in control.async { [weak self] in self?.reopen() } }
            engine.prepare()
        } catch {
            discardEngine()
            throw error
        }
    }

    private func discardEngine() {
        guard let engine else { return }
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        self.deviceChange = nil
        engine.stop()
        buffers?.drain()
        buffers = nil
        // Outlives any report of a device change still being delivered, which must not be what frees it.
        control.asyncAfter(deadline: .now() + 1) { [engine] in withExtendedLifetime(engine) {} }
        self.engine = nil
    }

    /// Carries on after a device change, which stops the engine. Choosing a device also reports a change, with the engine still running.
    private func reopen() {
        guard engine?.isRunning != true else { return }
        discardEngine()
        guard recording else {
            if Self.input(device) != setUpFor { prepare() }
            return
        }
        do { try open() } catch {
            // The next microphone may not be ready yet, and a stopped engine reports no further changes.
            control.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reopen() }
        }
    }

    private struct Input: Equatable {
        var device: AudioDeviceID
        var rate: Double
        var channels: UInt32
    }

    /// The chosen microphone, or the default one, as Core Audio has it right now.
    private static func input(_ chosen: AudioDeviceID?) -> Input? {
        guard let device = chosen ?? read(kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject), AudioDeviceID(0)),
            let format = read(kAudioDevicePropertyStreamFormat, of: device, scope: kAudioDevicePropertyScopeInput, AudioStreamBasicDescription())
        else { return nil }
        return Input(device: device, rate: format.mSampleRate, channels: format.mChannelsPerFrame)
    }

    private static func read<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ empty: Value
    ) -> Value? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = empty
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func deviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.sampleRate / buffer.format.sampleRate) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.outFormat, frameCapacity: capacity) else { return }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: Self.outFormat)
        }
        guard let converter else { return }
        nonisolated(unsafe) var fed = false  // the input block runs synchronously inside convert
        converter.convert(to: out, error: nil) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard let data = out.floatChannelData?[0] else { return }
        let chunk = UnsafeBufferPointer(start: data, count: Int(out.frameLength))
        samples.append(contentsOf: chunk)
        if let onLevel, !chunk.isEmpty {
            onLevel((chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count)).squareRoot())
        }
    }
}

// AVAudioSinkNode delivers each hardware buffer on the real-time thread. Copy it before the callback returns
// so conversion and level updates can run off that thread. https://developer.apple.com/documentation/avfaudio/avaudiosinknode
private final class InputBuffers: @unchecked Sendable {
    private let buffers: [AVAudioPCMBuffer]
    private let consume: (AVAudioPCMBuffer) -> Void
    private let ready: DispatchSourceUserDataAdd
    private let pending = Atomic<Int>(0)
    private var write = 0
    private var read = 0

    init(format: AVAudioFormat, capacity: AVAudioFrameCount, queue: DispatchQueue, consume: @escaping (AVAudioPCMBuffer) -> Void) throws {
        self.consume = consume
        buffers = try (0..<32).map { _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw CocoaError(.featureUnsupported) }
            return buffer
        }
        ready = DispatchSource.makeUserDataAddSource(queue: queue)
        ready.setEventHandler { [weak self] in self?.drain() }
        ready.activate()
    }

    func receive(_ frames: AVAudioFrameCount, _ data: UnsafePointer<AudioBufferList>) -> OSStatus {
        guard pending.load(ordering: .acquiring) < buffers.count else { return kAudioUnitErr_CannotDoInCurrentContext }
        let buffer = buffers[write]
        guard frames <= buffer.frameCapacity else { return kAudioUnitErr_TooManyFramesToProcess }
        buffer.frameLength = frames
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
        let outputs = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard inputs.count == outputs.count else { return kAudioUnitErr_FormatNotSupported }
        for index in inputs.indices {
            guard let from = inputs[index].mData, let to = outputs[index].mData,
                  inputs[index].mDataByteSize == outputs[index].mDataByteSize else { return kAudioUnitErr_FormatNotSupported }
            to.copyMemory(from: from, byteCount: Int(inputs[index].mDataByteSize))
        }
        write = (write + 1) % buffers.count
        pending.add(1, ordering: .releasing)
        ready.add(data: 1)
        return noErr
    }

    func drain() {
        while pending.load(ordering: .acquiring) > 0 {
            consume(buffers[read])
            read = (read + 1) % buffers.count
            pending.subtract(1, ordering: .releasing)
        }
    }
}

public struct Microphone: Identifiable, Hashable, Sendable {
    /// Core Audio device UID.
    public let id: String
    public let name: String
    /// How it connects: one of Core Audio's kAudioDeviceTransportType values.
    public let transport: UInt32
}
