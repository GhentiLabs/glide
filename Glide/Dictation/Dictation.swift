import AppKit
import ApplicationServices
import AudioCapture
import Carbon.HIToolbox
import Cleaner
import EditTracker
import FieldContext
import GlideCore
import HotkeyEngine
import Inserter
import Learning
import Overlay
import Recognizer
import Refiner
import Store
import os

@MainActor @Observable
final class Dictation {
    private let store: Store
    private let audio: AudioStore
    let recognizer: SpeechRecognizer
    private let personalization: Personalization
    private let bar: BarModel
    @ObservationIgnored var onReady: () -> Void = {}

    /// 0...1 while the model downloads or loads; nil once it is ready.
    private(set) var modelProgress: Double? = 0 {
        didSet { bar.progress = modelProgress }
    }
    private(set) var modelFailed = false
    private(set) var hasAccessibility = AXIsProcessTrusted()
    private(set) var hasMicrophone = AudioRecorder.isAuthorized
    private(set) var microphones = AudioRecorder.microphones
    private(set) var micTesting = false
    var paused = false {
        didSet {
            listener?.setPaused(paused)
            bar.paused = paused
        }
    }
    private(set) var shortcuts = UserDefaults.standard.data(forKey: "shortcuts")
        .flatMap { try? JSONDecoder().decode(Shortcuts.self, from: $0) } ?? Shortcuts() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(shortcuts), forKey: "shortcuts")
            listener?.setShortcuts(shortcuts)
            bar.hotkeyName = shortcuts.dictate.label
        }
    }
    var microphoneID: String {
        didSet {
            UserDefaults.standard.set(microphoneID, forKey: "microphoneID")
            recorder.microphoneID = microphoneID.isEmpty ? nil : microphoneID
        }
    }
    /// Getting-started tasks Home ticks off.
    var usedHandsFree = UserDefaults.standard.bool(forKey: "usedHandsFree") {
        didSet { UserDefaults.standard.set(usedHandsFree, forKey: "usedHandsFree") }
    }
    var usedPasteLast = UserDefaults.standard.bool(forKey: "usedPasteLast") {
        didSet { UserDefaults.standard.set(usedPasteLast, forKey: "usedPasteLast") }
    }
    /// The cleanup model Glide starts with.
    /// shortcut: Macs with 8 GB start on the small one, as the others take 2.3 GB or more and haven't been tried on one. Drop this once they have.
    static let standardCleanup: TernModel = ProcessInfo.processInfo.physicalMemory > 8 << 30 ? .compact : .small
    /// The cleanup model Settings has picked.
    private(set) var cleanupModel = UserDefaults.standard.string(forKey: "cleanupModel").flatMap(TernModel.init) ?? standardCleanup
    /// It has loaded and can clean dictation.
    private(set) var cleanupReady = false
    /// How much of the cleanup model has downloaded, if it had to be.
    private(set) var cleanupProgress = 1.0
    private(set) var cleanupProblem: String?
    /// The first-run hotkey check: the key works, but nothing is transcribed.
    var listenOnly = false
    @ObservationIgnored private lazy var barPanel = BarPanel(model: bar)
    @ObservationIgnored private let recorder = AudioRecorder()
    /// Whether a key press may start the microphone itself, without waiting for a busy main thread.
    @ObservationIgnored private let armed = OSAllocatedUnfairLock(initialState: false)
    /// What cleans now, and which model it is. While another one is picked and gets ready, this one carries on.
    @ObservationIgnored private lazy var cleaner = (model: cleanupModel, actor: Cleaner(cleanupModel))
    @ObservationIgnored private var cleanupLoad: Task<Void, Never>?
    @ObservationIgnored private let cues = Cues()
    @ObservationIgnored private let guide = PermissionGuide()
    @ObservationIgnored private var listener: HotkeyListener?
    @ObservationIgnored private(set) var recording = false
    @ObservationIgnored private var snapshot: Task<FieldSnapshot?, Never>?
    @ObservationIgnored private var frontApp: String?
    @ObservationIgnored private var lastTranscript: String?
    /// Watches the field after the last paste; a new dictation cancels it.
    @ObservationIgnored private var tracking: Task<Void, Never>?
    private let log = Logger(subsystem: "com.ghentilabs.glide", category: "dictation")

    init(store: Store, audio: AudioStore, recognizer: SpeechRecognizer, personalization: Personalization, bar: BarModel) {
        self.store = store
        self.audio = audio
        self.recognizer = recognizer
        self.personalization = personalization
        self.bar = bar
        microphoneID = UserDefaults.standard.string(forKey: "microphoneID") ?? ""
        recorder.microphoneID = microphoneID.isEmpty ? nil : microphoneID
    }

    var status: String {
        if paused { return "Paused" }
        if !hasAccessibility { return "Needs Accessibility permission" }
        if modelFailed { return "Speech model failed to load" }
        if let modelProgress { return "Getting the speech model ready, \(Int(modelProgress * 100))%" }
        return "Hold \(shortcuts.dictate.label) to dictate"
    }

    func launch() async {
        Ducker.restore()  // undo a duck left by a crash
        barPanel.show()
        bar.hotkeyName = shortcuts.dictate.label
        recorder.onLevel = { [bar] level in Task { @MainActor in bar.push(level: level) } }
        bar.onStop = { [weak self] in self?.endHandsFree(.submit) }
        bar.onCancel = { [weak self] in self?.endHandsFree(.cancel) }
        Task { await loadModel() }
        await waitForAccessibility()
    }

    func retryModel() { Task { await loadModel() } }

    private func loadModel() async {
        modelFailed = false
        do {
            try await recognizer.prepare { [weak self] fraction in
                Task { @MainActor in if self?.modelProgress != nil { self?.modelProgress = fraction } }
            }
            modelProgress = nil
            arm()
            onReady()
            Task { await personalization.relabel() }
        } catch {
            log.error("model load failed: \(error.localizedDescription, privacy: .public)")
            modelFailed = true
            return
        }
        loadCleanup()
    }

    func pickCleanup(_ model: TernModel) {
        cleanupModel = model
        UserDefaults.standard.set(model.rawValue, forKey: "cleanupModel")
        loadCleanup()
    }

    /// Dictation works without it: text goes out as transcribed, or as the model before it cleans it, until it loads.
    private func loadCleanup() {
        cleanupLoad?.cancel()
        (cleanupReady, cleanupProgress, cleanupProblem) = (false, 1, nil)
        cleanupLoad = Task { await loadCleanup(cleanupModel) }
    }

    private func loadCleanup(_ model: TernModel) async {
        let next = cleaner.model == model ? cleaner : (model: model, actor: Cleaner(model))
        while !cleanupReady {
            do {
                try await next.actor.prepare(standIn: !cleaner.actor.isLoaded) { [weak self] fraction in
                    Task { @MainActor in if self?.cleanupModel == model { self?.cleanupProgress = fraction } }
                }
                // Another one was picked meanwhile.
                guard !Task.isCancelled else { return }
                cleaner = next
                cleanupReady = true
            } catch {
                guard !Task.isCancelled else { return }
                log.error("cleanup model load failed: \(error.localizedDescription, privacy: .public)")
                // Files already finished are kept, so trying again is cheap. A model that arrived but won't load stays that way.
                switch error {
                case let error as Cleaner.NoRoom: cleanupProblem = "Needs \(error.needed.formatted(.byteCount(style: .file))) free"
                case is URLError, HubModel.DownloadError.badResponse: cleanupProblem = "Will try again on Wi-Fi"
                default: return cleanupProblem = "Failed to load"
                }
                guard (try? await Task.sleep(for: .seconds(600))) != nil else { return }
                cleanupProblem = nil
            }
        }
    }

    /// The event tap needs Accessibility. Setup asks for it; after setup a toast offers the guide.
    private func waitForAccessibility() async {
        if !AXIsProcessTrusted() && UserDefaults.standard.bool(forKey: "setupDone") {
            bar.show(Toast(
                symbol: "hand.raised", title: "Glide needs Accessibility",
                message: "It lets Glide hear your hotkey and type at your cursor.",
                actions: [.init("Open Settings", primary: true) { [weak self] in self?.guideAccessibility() }], duration: 20))
        }
        let listener = HotkeyListener(
            shortcuts: shortcuts,
            onStart: { [recorder, armed] in if armed.withLock({ $0 }) { recorder.start { _ in } } },  // `handle` tries again and reports
            onAction: { [weak self] action in MainActor.assumeIsolated { self?.handle(action) } },
            onPasteLast: { [weak self] in MainActor.assumeIsolated { self?.pasteLast() } })
        while (try? listener.start()) == nil {
            try? await Task.sleep(for: .seconds(1))
        }
        listener.setShortcuts(shortcuts)
        listener.setPaused(paused)
        self.listener = listener
        hasAccessibility = true
    }

    // MARK: Permissions and the microphone check

    func requestMicrophone() {
        Task {
            if await AudioRecorder.requestPermission() {
                hasMicrophone = true
            } else {
                _ = await guide.guide(.microphone) { AudioRecorder.isAuthorized }
                hasMicrophone = AudioRecorder.isAuthorized
            }
            arm()
        }
    }

    private func arm() {
        guard modelProgress == nil, AudioRecorder.isAuthorized else { return }
        recorder.prepare()
        armed.withLock { $0 = true }
    }

    func guideAccessibility() {
        // Registers Glide in the Accessibility list so its switch is there to turn on.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        Task { _ = await guide.guide(.accessibility) { AXIsProcessTrusted() } }
    }

    func refreshMicrophones() { microphones = AudioRecorder.microphones }

    // MARK: Shortcuts

    /// Sends every key to `onPress` and nowhere else, until called with nil. False when Glide can't listen now.
    @discardableResult func pickShortcut(_ onPress: (@MainActor (HotkeyListener.Press) -> Void)?) -> Bool {
        guard let listener, onPress == nil || !recording else { return false }
        if let onPress {
            listener.pick { press in MainActor.assumeIsolated { onPress(press) } }
        } else {
            listener.pick(nil)
        }
        return true
    }

    func setShortcut(_ action: Shortcuts.Action, to shortcut: Shortcut) throws(Shortcuts.Problem) { try shortcuts.set(action, to: shortcut) }

    func resetShortcut(_ action: Shortcuts.Action) { shortcuts.reset(action) }

    // MARK: Microphone test

    func startMicTest() {
        guard !micTesting, !recording, AudioRecorder.isAuthorized else { return }
        do {
            try recorder.start()
            micTesting = true
        } catch {
            log.error("microphone test failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stopMicTest() {
        guard micTesting else { return }
        _ = recorder.stop()
        micTesting = false
        bar.resetLevel()
    }

    // MARK: Dictation

    private func endHandsFree(_ action: HotkeyGesture.Action) {
        listener?.reset()
        handle(action)
    }

    private func handle(_ action: HotkeyGesture.Action) {
        switch action {
        case .start:
            guard !micTesting else { return }
            if let modelProgress {
                if modelFailed { return show(.error(.modelUnavailable)) }
                show(.initializing)
                return bar.show(Toast(
                    symbol: "arrow.down.circle", title: "Glide is almost ready",
                    message: "The speech model is \(Int(modelProgress * 100))% loaded.", duration: 4))
            }
            guard AudioRecorder.isAuthorized else {
                log.error("microphone not authorized")
                _ = recorder.stop()
                return show(.error(.microphoneDenied))
            }
            recording = true
            bar.resetLevel()
            show(.recording(handsFree: false))
            // Usually on since the key press.
            recorder.start { [weak self] error in Task { @MainActor in self?.microphoneFailed(error) } }
            frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            tracking?.cancel()
            snapshot = listenOnly ? nil : Task.detached { FieldContext.snapshot() }
            play(.start)
            if UserDefaults.standard.object(forKey: "duckAudio") as? Bool ?? true { Ducker.duck() }
            log.notice("recording from \(self.recorder.deviceName, privacy: .public)")
        case .latchHandsFree:
            if recording {
                show(.recording(handsFree: true))
                if !listenOnly { usedHandsFree = true }
            }
        case .cancel:
            guard recording else { return show(.idle) }
            log.notice("cancelled")
            _ = recorder.stop()
            recording = false
            Ducker.restore()
            play(.cancel)
            show(.idle)
        case .submit:
            guard recording else { return show(.idle) }
            recording = false
            let samples = recorder.stop()
            Ducker.restore()
            play(.stop)
            Task { await finish(samples, released: .now) }
        }
    }

    private func microphoneFailed(_ error: any Error) {
        log.error("microphone failed: \(error.localizedDescription, privacy: .public)")
        guard recording else { return }
        _ = recorder.stop()
        recording = false
        Ducker.restore()
        show(.error(.microphoneDenied))
    }

    private func finish(_ samples: [Float], released: ContinuousClock.Instant) async {
        guard !listenOnly else { return show(.completed) }
        let peak = samples.lazy.map(abs).max() ?? 0
        log.notice("captured \(samples.count / 16) ms, peak \(peak)")
        // A muted or denied microphone records exact silence rather than failing.
        guard peak > 0.0005 else {
            log.error("microphone delivered silence")
            return show(.error(.microphoneDenied))
        }
        show(.transcribing)
        let recognized: String
        do {
            recognized = try await recognizer.transcribe(samples, profile: personalization.speechProfile)
        } catch {
            log.error("recognition failed: \(error.localizedDescription, privacy: .public)")
            return show(.error(.recognitionFailed(error.localizedDescription)))
        }
        let raw = personalization.applySpellings(to: recognized.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !raw.isEmpty else {
            log.notice("recognizer returned no text")
            return show(.error(.nothingHeard))
        }
        var field = await snapshot?.value
        let appID = field?.bundleID ?? frontApp
        let style = personalization.style(for: appID)
        let cleaned = await cleaner.actor.clean(raw, style: style, spokenQuotes: UserDefaults.standard.bool(forKey: "spokenQuotes"))
        guard !cleaned.isEmpty else { return show(.error(.nothingHeard)) }
        let cleanup = await cleaner.actor.isLoaded ? (cleaned == raw ? "unchanged" : "changed") : "not loaded yet"
        log.notice("cleanup: \(cleanup, privacy: .public)")
        // A Chromium browser shows its page's fields a couple of seconds after the first ask, so ask again.
        if field == nil { field = await Task.detached { FieldContext.snapshot() }.value }
        let smart = UserDefaults.standard.object(forKey: "smartSpacing") as? Bool ?? true
        let text = smart && field?.isSecure == false ? Refiner.join(cleaned, after: field?.before, isCommonWord: Personalization.isCommonWord) : cleaned
        // A browser that hides its fields still turns on secure input for a password one.
        let secure = field?.isSecure == true || (field?.value == nil && IsSecureEventInputEnabled())
        var record = DictationRecord(app: field?.bundleID ?? appID, recognizerTranscript: secure ? nil : recognized,
                                     rawTranscript: raw, refinedText: text.trimmingCharacters(in: .whitespaces))
        if style != .natural { record.style = style }
        store.add(record)
        lastTranscript = cleaned

        if secure {
            skip(record.id, .passwordField)
            bar.show(Toast(
                symbol: "lock", title: "Glide doesn't type into password fields",
                message: "Your words are saved. Paste them yourself if you meant to.", keycap: shortcuts.pasteLast.label))
            return show(.idle)
        }
        // Never for a password field: that recording would hold the password.
        if UserDefaults.standard.object(forKey: "keepRecordings") as? Bool ?? true { keepRecording(samples, for: record.id) }
        Telemetry.event("dictation", ["seconds": Self.bucket(Double(samples.count) / 16_000)])
        log.notice("release to paste: \(Int((ContinuousClock.now - released) / .milliseconds(1))) ms for \(samples.count / 16) ms of audio")
        if field != nil { show(.completed) }
        let before = field?.value == nil ? nil : await Task.detached { FieldContext.currentValue() }.value
        let read = await Inserter.paste(text)
        // Browsers and Electron apps can hide a focused field that takes a paste fine, so only an unread paste means there was none.
        guard field != nil || read else {
            skip(record.id, .fieldUnreadable)
            bar.show(Toast(
                symbol: "text.cursor", title: "No text field in focus",
                message: "Your words are saved. Click where you want them and paste.", keycap: shortcuts.pasteLast.label, duration: 8))
            return show(.idle)
        }
        if field == nil { show(.completed) }
        offerHandsFreeTip()
        await confirmPaste(text, before: before, read: read)
        track(record.id, pasted: text)
    }

    // MARK: Learning from edits

    /// Follows the field after a paste and stores what the user left there.
    private func track(_ id: UUID, pasted: String) {
        guard UserDefaults.standard.object(forKey: "learnFromEdits") as? Bool ?? true else { return skip(id, .learningOff) }
        let returns: @Sendable () -> Int = { [listener] in listener?.returnCount ?? 0 }
        tracking = Task { [weak self] in
            guard let field = await Task.detached(operation: { FieldContext.trackedField() }).value else {
                self?.skip(id, .fieldUnreadable)
                return
            }
            let result = await EditTracker.track(pasted: pasted, returns: returns) {
                // Reading a field while its app is in the background would follow edits the user isn't making.
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == field.pid else { return .paused }
                switch FieldContext.read(field) {
                case .text(let text, let cursor): return .text(text, cursor: cursor)
                case .failed: return .failed
                case .gone: return .gone
                }
            }
            await self?.personalization.settle(id, result, kind: field.kind)
        }
    }

    private func keepRecording(_ samples: [Float], for id: UUID) {
        let audio = audio
        Task.detached(priority: .utility) {
            do { try audio.save(try Opus.encode(samples), for: id) } catch {
                Logger(subsystem: "com.ghentilabs.glide", category: "dictation").error("couldn't keep recording: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Coarse length buckets, so usage events can't fingerprint a dictation.
    private static func bucket(_ seconds: Double) -> String {
        switch seconds {
        case ..<5: "under 5"
        case ..<15: "5 to 15"
        case ..<60: "15 to 60"
        default: "over 60"
        }
    }

    /// The key that seals recordings on this Mac, made once and kept in the keychain.
    private func skip(_ id: UUID, _ reason: SkipReason) {
        store.setFinal(id, text: nil, source: .field, diff: [], labellerVersion: Labeller.version, skipReason: reason)
    }

    /// A paste that landed changes the field. If a readable field is still unchanged a second later, the paste was lost
    /// (the app read the clipboard but inserted nothing, or never read it), so the text goes in through Accessibility.
    private func confirmPaste(_ text: String, before: String?, read: Bool) async {
        guard let before else { return log.notice("paste \(read ? "read" : "never read", privacy: .public); field unreadable, not confirmed") }
        let started = ContinuousClock.now
        while ContinuousClock.now - started < .seconds(1) {
            if await Task.detached(operation: { FieldContext.currentValue() }).value != before {
                return log.notice("paste landed after \(Int((ContinuousClock.now - started) / .milliseconds(1))) ms")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let inserted = await Task.detached { FieldContext.insert(text) }.value
        log.notice("paste \(read ? "was read but" : "was never read and", privacy: .public) didn't land; accessibility insert \(inserted ? "worked" : "failed", privacy: .public)")
        Telemetry.event("paste_fallback", ["read": read ? "yes" : "no", "inserted": inserted ? "yes" : "no"])
    }

    private func pasteLast() {
        guard let lastTranscript else {
            return bar.show(Toast(symbol: "text.cursor", title: "Nothing to paste yet", duration: 3))
        }
        usedPasteLast = true
        Task { await Inserter.paste(lastTranscript) }
    }

    private func offerHandsFreeTip() {
        guard store.records.count >= 3, !UserDefaults.standard.bool(forKey: "tipHandsFreeShown") else { return }
        UserDefaults.standard.set(true, forKey: "tipHandsFreeShown")
        bar.show(Toast(
            .tip, symbol: "hand.tap", title: "Double-tap to keep recording",
            message: "Tap \(shortcuts.dictate.label) twice and Glide listens until you press it again.", keycap: shortcuts.dictate.label, duration: 9))
    }

    private func play(_ cue: Cues.Cue) {
        cues.enabled = UserDefaults.standard.object(forKey: "soundsEnabled") as? Bool ?? true
        cues.play(cue)
    }

    private func show(_ state: SessionState) {
        bar.state = state
        if case .error(let error) = state { bar.show(toast(for: error)) }
        switch state {
        case .completed, .error, .initializing:
            Task {
                try? await Task.sleep(for: .seconds(state == .completed ? 0.9 : 1.6))
                if bar.state == state { bar.state = .idle }
            }
        default:
            break
        }
    }

    private func toast(for error: SessionError) -> Toast {
        switch error {
        case .microphoneDenied:
            Toast(
                symbol: "mic.slash", title: "Glide can't hear you",
                message: "Turn on the microphone for Glide in System Settings.",
                actions: [.init("Open Settings", primary: true) { [weak self] in self?.requestMicrophone() }], duration: 10)
        case .accessibilityDenied:
            Toast(
                symbol: "hand.raised", title: "Glide needs Accessibility",
                actions: [.init("Open Settings", primary: true) { [weak self] in self?.guideAccessibility() }], duration: 10)
        case .modelUnavailable:
            Toast(
                symbol: "arrow.down.circle", title: "The speech model isn't ready",
                message: modelFailed ? "It failed to load." : "It's still being set up.",
                actions: modelFailed ? [.init("Try Again", primary: true) { [weak self] in self?.retryModel() }] : [])
        case .nothingHeard:
            Toast(symbol: "waveform", title: "Nothing heard", message: "Hold \(shortcuts.dictate.label) while you speak, then let go.", duration: 4)
        case .recognitionFailed(let reason):
            Toast(symbol: "exclamationmark.triangle", title: "Couldn't transcribe that", message: reason)
        case .insertionFailed:
            Toast(symbol: "text.cursor", title: "Couldn't insert the text", keycap: shortcuts.pasteLast.label)
        }
    }
}
