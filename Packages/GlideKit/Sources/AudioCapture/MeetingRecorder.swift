import Accelerate
@preconcurrency import AVFoundation
import CoreAudio

/// Records a call as two 16 kHz mono files: the microphone, and what the Mac plays (all but Glide) through a Core Audio process tap. Everything rather than the call
/// app alone, since FaceTime and Safari play through system processes. Both are padded to wall-clock time, so a
/// word at 12 s in one file is at 12 s in the other.
///
/// The microphone is only listened to. macOS's echo cancellation reconfigures it for every app, which left the call app with
/// no microphone at all, so the call's sound from the speakers is taken out of the recording instead (`EchoRemover`).
///
/// A meeting in a room is one file from the microphone.
public final class MeetingRecorder: @unchecked Sendable {
    public static let micFile = "mic.caf", callFile = "call.caf", roomFile = "audio.caf"

    /// Runs every start, stop and restart. Never the queue a device change is reported on: tearing the engine down there can deadlock.
    private let control = DispatchQueue(label: "Glide meeting recorder", qos: .userInitiated)
    // The properties down to `configObserver` are used only on `control`.
    private var engine = AVAudioEngine()
    private var recording = false
    private var pausedAt: Date?
    public var elapsed: TimeInterval { control.sync { mic.elapsed(at: pausedAt ?? .now) } }
    public var microphoneLevel: Float { mic.level }
    public var callLevel: Float { call?.level ?? 0 }
    /// What each track gained since the last call, at 16 kHz, so it can be transcribed while it's recorded.
    public func take() -> (mic: [Float], call: [Float]) { (mic.take(), call?.take() ?? []) }
    private let mic: Track
    /// Nil for a meeting in a room.
    private let call: Track?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var configObserver: NSObjectProtocol?

    public init(folder: URL, call: Bool = true) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let origin = Date()
        mic = try Track(url: folder.appendingPathComponent(call ? Self.micFile : Self.roomFile), origin: origin)
        self.call = call ? try Track(url: folder.appendingPathComponent(Self.callFile), origin: origin) : nil
    }

    public func start() throws {
        do {
            try control.sync {
                try startMic()
                try startTap()
                recording = true
            }
        } catch {
            stop()
            throw error
        }
    }

    public func pause() {
        control.sync {
            guard recording else { return }
            recording = false
            pausedAt = .now
            stopMic()
            stopTap()
        }
    }

    public func resume() throws {
        try control.sync {
            guard let pausedAt else { return }
            let now = Date()
            let gap = now.timeIntervalSince(pausedAt)
            mic.skip(gap)
            call?.skip(gap)
            do {
                try startTap()
                try startMic()
                self.pausedAt = nil
                recording = true
            } catch {
                stopMic()
                stopTap()
                self.pausedAt = now
                throw error
            }
        }
    }

    public func stop() {
        control.sync {
            recording = false
            pausedAt = nil
            stopMic()
            stopTap()
            mic.close()
            call?.close()
        }
    }

    /// Carries on after a device change, which stops the engine. AirPods leaving also take the output the tap is tied to.
    private func restart() {
        guard recording, !engine.isRunning else { return }
        stopMic()
        stopTap()
        do {
            try startMic()
            try startTap()
        } catch {
            stopTap()
            // The next device may not be ready yet, and a stopped engine reports no further changes. The kept engine may be
            // holding on to the old device, so the next try gets a new one.
            stopMic()
            // Outlives any report of a device change still being delivered, which must not be what frees it.
            control.asyncAfter(deadline: .now() + 1) { [engine] in withExtendedLifetime(engine) {} }
            engine = AVAudioEngine()
            control.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.restart() }
        }
    }

    private func startMic() throws {
        let input = engine.inputNode
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, control] _ in control.async { [weak self] in self?.restart() } }
        // nil takes the node's current format, which a device change can alter between reading it and installing the tap.
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [mic] buffer, _ in mic.append(buffer) }
        engine.prepare()
        try engine.start()
    }

    private func stopMic() {
        guard let configObserver else { return }
        NotificationCenter.default.removeObserver(configObserver)
        self.configObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func stopTap() {
        if let procID {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        (procID, aggregate, tap) = (nil, AudioObjectID(kAudioObjectUnknown), AudioObjectID(kAudioObjectUnknown))
    }

    private func startTap() throws {
        guard let call else { return }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: CallApps.ownProcess().map { [$0] } ?? [])
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "create the audio tap")
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "read the tap's format")
        guard let tapFormat = AVAudioFormat(streamDescription: &format) else { throw CocoaError(.featureUnsupported) }
        // The tap must be the only input stream. Adding a duplex output device can put its mic first in the buffer list.
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Glide meeting", kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "create the recording device")
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, DispatchQueue(label: "Glide call audio")) { [call] _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: tapFormat, bufferListNoCopy: input, deallocator: nil) else { return }
            call.append(buffer)
        }, "listen to the call")
        try check(AudioDeviceStart(aggregate, procID), "start recording the call")
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Couldn't \(what) (\(status))."]) }
    }
}

/// One of the two files. Appended to from one audio thread at a time.
final class Track: @unchecked Sendable {
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let file: AVAudioFile
    private var origin: Date
    private var lastBuffer = Date.distantPast
    private var loudness: Float = 0
    /// How loud the last buffer was, 0...1 from −50 to −10 dB, which is where speech is.
    var level: Float { lock.withLock { Date.now.timeIntervalSince(lastBuffer) < 0.6 ? loudness : 0 } }
    func elapsed(at date: Date) -> TimeInterval { lock.withLock { max(0, date.timeIntervalSince(origin)) } }
    /// Written to the file since the last `take`.
    private var fresh: [Float] = []
    func take() -> [Float] {
        lock.withLock {
            defer { fresh = [] }
            return fresh
        }
    }

    func skip(_ gap: TimeInterval) {
        lock.withLock {
            origin.addTimeInterval(gap)
            converter = nil
            lastBuffer = .distantPast
        }
    }
    private var converter: AVAudioConverter?
    private let lock = NSLock()

    init(url: URL, origin: Date) throws {
        // 16-bit on disk: an hour is 115 MB, and it only lives until the transcript is made.
        file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16],
            commonFormat: .pcmFormatFloat32, interleaved: false)
        self.origin = origin
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            if converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: Self.format)
                // AVAudioConverter mixes more than two channels down to silence, so a device with more is heard on its first.
                if buffer.format.channelCount > 2 { converter?.channelMap = [0] } else { converter?.downmix = true }
            }
            guard let converter else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return }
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
            // Silence for any gap, such as before the first buffer or while the microphone switched devices.
            // shortcut: wall-clock alignment is good to a buffer (~0.1 s); use the buffers' host times if lines interleave wrongly.
            let due = AVAudioFramePosition((Date().timeIntervalSince(origin) * 16_000).rounded()) - AVAudioFramePosition(out.frameLength)
            if due - file.length > 8_000, let silence = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(due - file.length)) {
                silence.frameLength = silence.frameCapacity
                try? file.write(from: silence)
                fresh += [Float](repeating: 0, count: Int(silence.frameLength))
            }
            if let samples = out.floatChannelData?[0] {
                let samples = UnsafeBufferPointer(start: samples, count: Int(out.frameLength))
                fresh += samples
                loudness = min(max((20 * log10(max(vDSP.rootMeanSquare(samples), 1e-5)) + 50) / 40, 0), 1)
                lastBuffer = .now
            }
            try? file.write(from: out)
        }
    }

    func close() { lock.withLock { file.close() } }
}

/// Which call apps are using the microphone, through Core Audio's per-process state.
public enum CallApps {
    /// Bundle ID prefixes of call apps and browsers (for Meet), with the name the user knows.
    static let known: [(prefix: String, name: String)] = [
        ("us.zoom.xos", "Zoom"), ("com.microsoft.teams", "Teams"), ("com.apple.FaceTime", "FaceTime"),
        ("com.tinyspeck.slackmacgap", "Slack"), ("com.hnc.Discord", "Discord"), ("com.cisco.webexmeetingsapp", "Webex"),
        ("Cisco-Systems.Spark", "Webex"), ("com.google.Chrome", "Chrome"), ("com.brave.Browser", "Brave"),
        ("company.thebrowser.Browser", "Arc"), ("com.microsoft.edgemac", "Edge"), ("org.mozilla.firefox", "Firefox"),
        ("com.apple.WebKit.GPU", "Safari"),
    ]

    struct Process {
        let bundleID: String
        let usesMicrophone: Bool
    }

    /// The first known call app using the microphone: its name and the prefix to tap.
    public static func active() -> (name: String, prefix: String)? {
        let using = processes().filter(\.usesMicrophone).map(\.bundleID)
        return known.first { app in using.contains { $0.hasPrefix(app.prefix) } }.map { ($0.name, $0.prefix) }
    }

    static func processes() -> [Process] {
        let ids: [AudioObjectID] = array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) ?? []
        return ids.compactMap { id in
            guard let bundleID = string(id, kAudioProcessPropertyBundleID) else { return nil }
            let input: UInt32 = value(id, kAudioProcessPropertyIsRunningInput) ?? 0
            return Process(bundleID: bundleID, usesMicrophone: input != 0)
        }
    }

    static func ownProcess() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.load(as: T.self)
    }

    /// Core Audio hands back a retained string, which is released here.
    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func array<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [T]? {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        return Array(unsafeUninitializedCapacity: Int(size) / MemoryLayout<T>.stride) { buffer, count in
            count = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!) == noErr
                ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }
}
