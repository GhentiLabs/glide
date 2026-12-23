import AppKit
import ApplicationServices
import AudioCapture
import Carbon.HIToolbox
import Cleaner
import CryptoKit
import EditTracker
import FieldContext
import GlideCore
import HotkeyEngine
import Inserter
import IOKit.ps
import Learning
import Overlay
import Recognizer
import Refiner
import Store
import os

/// Runs Glide: hotkey → microphone → Fluid Speech Pro → cleanup model → rules → paste → edit tracking, plus the state every window reads.
@MainActor @Observable
final class AppModel {
    let store = Store(directory: Store.defaultDirectory)
    let audio = AudioStore(directory: AudioStore.defaultDirectory, key: AppModel.audioKey())
    let meetings = MeetingStore(directory: MeetingStore.defaultDirectory)
    /// The call being recorded, and the app it is in; nil when none is.
    var meetingPaused = false
    @ObservationIgnored var meetingPanel: NSPanel?
    @ObservationIgnored var zoomCall = ZoomCall()
    var meeting: (meeting: Meeting, recorder: MeetingRecorder, app: String?)?
    /// What has been said so far in the meeting being recorded. The finished transcript is made again from the whole recording.
    var live: Meeting?
    /// The meeting whose transcript is being made.
    var transcribing: Set<UUID> = []
    let voices = VoiceStore(url: VoiceStore.defaultURL)
    /// Files and links whose audio is still being fetched.
    var importing = 0
    var installingDownloader = false
    let account: Account
    let bar = BarModel()
    /// Which tab of Dictionary is open, so Training can send the user to Corrections.
    var showsCorrections = false
    @ObservationIgnored private(set) lazy var player = RecordingPlayer(audio: audio, recognizer: recognizer)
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
    /// The app the user last worked in, named in the Home headline.
    private(set) var lastApp: NSRunningApplication?
    /// Getting-started tasks Home ticks off.
    var usedHandsFree = UserDefaults.standard.bool(forKey: "usedHandsFree") {
        didSet { UserDefaults.standard.set(usedHandsFree, forKey: "usedHandsFree") }
    }
    var usedPasteLast = UserDefaults.standard.bool(forKey: "usedPasteLast") {
        didSet { UserDefaults.standard.set(usedPasteLast, forKey: "usedPasteLast") }
    }
    /// Every training run, newest first, for the Training page. Counts only, never text.
    private(set) var trainingRuns: [TrainingRun] = UserDefaults.standard.data(forKey: "trainingRuns")
        .flatMap { try? JSONDecoder().decode([TrainingRun].self, from: $0) } ?? []
    private(set) var isTraining = false
    @ObservationIgnored private var speechProfile = SpeechProfile()
    @ObservationIgnored private var boostedWords: Set<String> = []
    @ObservationIgnored private var trainingIDs: Set<UUID> = []
    @ObservationIgnored private let trainingChanged = OSAllocatedUnfairLock(initialState: false)
    var styles = UserDefaults.standard.dictionary(forKey: "appStyles") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(styles, forKey: "appStyles") }
    }

    func style(for id: String?) -> WritingStyle {
        id.flatMap { styles[$0] }.flatMap(WritingStyle.init) ?? .natural
    }
    /// Progress during a run or the reason Train Now did nothing.
    private(set) var trainingNote: String?
    /// The cleanup model Glide starts with.
    /// shortcut: Macs with 8 GB start on the small one, as the others take 2.3 GB or more and haven't been tried on one. Drop this once they have.
    static let standardCleanup: TernModel = ProcessInfo.processInfo.physicalMemory > 8 << 30 ? .compact : .small
    /// The cleanup model Settings has picked.
    private(set) var cleanupModel = UserDefaults.standard.string(forKey: "cleanupModel").flatMap(TernModel.init) ?? standardCleanup
    /// It has loaded, so it can clean and train.
    private(set) var cleanupReady = false
    /// How much of the cleanup model has downloaded, if it had to be.
    private(set) var cleanupProgress = 1.0
    private(set) var cleanupProblem: String?
    /// The first-run hotkey check: the key works, but nothing is transcribed.
    var listenOnly = false
    /// Set by the menu bar label, which SwiftUI renders at launch.
    @ObservationIgnored var openWindow: (String) -> Void = { _ in }

    @ObservationIgnored private lazy var barPanel = BarPanel(model: bar)
    @ObservationIgnored private let recorder = AudioRecorder()
    /// Whether a key press may start the microphone itself, without waiting for a busy main thread.
    @ObservationIgnored private let armed = OSAllocatedUnfairLock(initialState: false)
    @ObservationIgnored let recognizer = SpeechRecognizer(isCommonWord: { await AppModel.isCommonWord($0) })
    /// What cleans now, and which model it is. While another one is picked and gets ready, this one carries on.
    @ObservationIgnored private lazy var cleaner = (model: cleanupModel, actor: Cleaner(cleanupModel))
    @ObservationIgnored private var cleanupLoad: Task<Void, Never>?
    /// Lets macOS pick an idle time each day to tune the cleanup model on the user's corrections.
    @ObservationIgnored private let nightly = NSBackgroundActivityScheduler(identifier: "com.ghentilabs.glide.cleanup-learning")
    @ObservationIgnored private let cues = Cues()
    @ObservationIgnored private let guide = PermissionGuide()
    @ObservationIgnored private var listener: HotkeyListener?
    @ObservationIgnored private var recording = false
    @ObservationIgnored private var snapshot: Task<FieldSnapshot?, Never>?
    @ObservationIgnored private var frontApp: String?
    @ObservationIgnored private var lastTranscript: String?
    /// Watches the field after the last paste; a new dictation cancels it.
    @ObservationIgnored private var tracking: Task<Void, Never>?
    private let log = Logger(subsystem: "com.ghentilabs.glide", category: "dictation")

    init() {
        account = Account(store: store, audio: audio)
        microphoneID = UserDefaults.standard.string(forKey: "microphoneID") ?? ""
        recorder.microphoneID = microphoneID.isEmpty ? nil : microphoneID
        lastApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if app?.bundleIdentifier != Bundle.main.bundleIdentifier { self?.lastApp = app } }
        }
        Task { await launch() }
    }

    var isSetupDone: Bool { UserDefaults.standard.bool(forKey: "setupDone") }

    var status: String {
        if paused { return "Paused" }
        if !hasAccessibility { return "Needs Accessibility permission" }
        if modelFailed { return "Speech model failed to load" }
        if let modelProgress { return "Getting the speech model ready, \(Int(modelProgress * 100))%" }
        return "Hold \(shortcuts.dictate.label) to dictate"
    }

    func open(_ window: String) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        openWindow(window)
    }

    func openSettings(_ tab: SettingsView.Tab? = nil) {
        if let tab { UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab") }
        UserDefaults.standard.set("settings", forKey: "mainSection")
        open("main")
    }

    private func launch() async {
        Ducker.restore()  // undo a duck left by a crash
        barPanel.show()
        bar.hotkeyName = shortcuts.dictate.label
        recorder.onLevel = { [bar] level in Task { @MainActor in bar.push(level: level) } }
        bar.onStop = { [weak self] in self?.endHandsFree(.submit) }
        bar.onCancel = { [weak self] in self?.endHandsFree(.cancel) }
        bar.onOpenSettings = { [weak self] in self?.openSettings() }
        store.onVocabularyChange = { [weak self] in self?.boost($0) }
        speechProfile = audio.loadProfile().flatMap { try? JSONDecoder().decode(SpeechProfile.self, from: $0) } ?? SpeechProfile()
        if speechProfile.isActive { Task { try? await recognizer.prepareSpeaker() } }
        store.onRecordsChange = { [weak self] changed, deleted in
            guard let self else { return }
            let affected = Set(changed + deleted)
            if !trainingIDs.isDisjoint(with: affected) { trainingChanged.withLock { $0 = true } }
            forgetSpeech(records: affected)
            account.recordsChanged(changed, deleted: deleted)
        }
        audio.prune(store.records)
        Telemetry.start()
        Telemetry.event("app_launched")
        boost(store.dictionary)
        Task { await loadModel() }
        scheduleLearning()
        Task { await watchForCalls() }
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
            transcribeWaitingMeetings()
            Task { await relabel() }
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

    /// Check even on Macs that restart Glide daily. Each model has its own three-day cooldown.
    private func scheduleLearning() {
        nightly.repeats = true
        nightly.interval = 6 * 60 * 60
        nightly.tolerance = 2 * 60 * 60
        nightly.qualityOfService = .utility
        nightly.schedule { [weak self] done in
            Task { @MainActor in
                guard let self else { return done(.finished) }
                await self.train(automatic: true)
                // Never .deferred: macOS retries that within minutes, and a run it keeps stopping would train from scratch all day.
                done(.finished)
            }
        }
    }

    /// Training's "Train Now": the nightly run, started by hand.
    func trainNow() { Task { await train() } }

    nonisolated private static var externalPower: Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled, let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSACPowerValue
    }

    var speechPairs: [SpeechPair] {
        Labeller.speechPairs(from: store.records, dictionary: store.dictionary, hasAudio: audio.has, isCommonWord: Self.isCommonWord)
    }

    private func train(automatic: Bool = false) async {
        let defaults = UserDefaults.standard
        guard !isTraining, defaults.object(forKey: "learnFromEdits") as? Bool ?? true else { return }
        if automatic && (!Self.externalPower || meeting != nil || !transcribing.isEmpty || recording) { return }
        isTraining = true
        defer { isTraining = false; trainingIDs.removeAll() }
        trainingChanged.withLock { $0 = false }
        trainingNote = nil
        nonisolated(unsafe) let scheduler = nightly
        let stop: @Sendable () -> Cleaner.Stop? = { [trainingChanged] in
            if trainingChanged.withLock({ $0 }) { return .dataChanged }
            guard UserDefaults.standard.object(forKey: "learnFromEdits") as? Bool ?? true else { return .disabled }
            return Cleaner.stopReason(automatic: automatic, externalPower: { Self.externalPower }, shouldDefer: { scheduler.shouldDefer })
        }

        func ready(_ model: String, _ corrections: [String]) -> Bool {
            guard !corrections.isEmpty else { return false }
            guard automatic else { return true }
            let known = Set(defaults.stringArray(forKey: "trained.\(model)") ?? [])
            let fresh = Set(corrections).subtracting(known).count
            let last = trainingRuns.first { $0.model == model && $0.report != nil }?.start ?? .distantPast
            return fresh >= (model == "speech" ? Labeller.minimumSpeechCorrections : Labeller.minimumNew) && Date.now.timeIntervalSince(last) >= 3 * 86400
        }

        func finish(_ model: String, start: Date, corrections: [String], result: Result<Cleaner.Report, Cleaner.Stop>) {
            trainingIDs.removeAll()
            var run = TrainingRun(start: start, seconds: Date.now.timeIntervalSince(start), report: try? result.get(), model: model)
            if case .failure(let reason) = result { run.stop = reason }
            if let report = run.report {
                defaults.set(corrections, forKey: "trained.\(model)")
                store.markHardToLearn(report.hardToLearn)
            }
            trainingRuns.insert(run, at: 0)
            trainingRuns = Array(trainingRuns.prefix(90))
            if let data = try? JSONEncoder().encode(trainingRuns) { defaults.set(data, forKey: "trainingRuns") }
        }

        let previous = trainingRuns.first?.start
        let voice = speechPairs
        let spoken = voice.filter(\.corrected).map { pair in
            let reviews = pair.fixes.map { $0.reviewed ? "1" : "0" }.joined()
            return String(Labeller.fingerprint(pair.id, target: pair.target + "|" + reviews, model: SpeechRecognizer.modelName))
        }
        if modelProgress == nil, ready("speech", spoken), voice.contains(where: { $0.heldOut && !$0.corrected }), stop() == nil {
            trainingIDs = Set(voice.map(\.id))
            let start = Date.now
            trainingNote = "Checking speech…"
            do {
                let result = try await recognizer.train(voice, current: speechProfile, samples: { [audio] id in
                    audio.load(id).flatMap { try? Opus.decode($0) }
                }, checkStop: { if let reason = stop() { throw reason } })
                if let reason = stop() { throw reason }
                let report = Cleaner.Report(trained: result.trained, validation: result.validation)
                if report.kept {
                    try audio.saveProfile(JSONEncoder().encode(result.candidate))
                    speechProfile = result.candidate
                }
                finish("speech", start: start, corrections: spoken, result: .success(report))
            } catch {
                let reason: Cleaner.Stop = switch error {
                case SpeechRecognizer.TrainingError.noSpeaker: .noSpeaker
                case SpeechRecognizer.TrainingError.vocabularyChanged: .dataChanged
                case let reason as Cleaner.Stop: reason
                default: .failed
                }
                finish("speech", start: start, corrections: spoken, result: .failure(reason))
            }
        }
        if cleanupReady, stop() == nil {
            let model = cleanupModel.rawValue
            let fitting = await cleaner.actor.fitting(store.records.map(Labeller.transcript))
            let pairs = Labeller.cleanupPairs(from: store.records, isMisspelled: { !Self.isCommonWord($0) }, fits: fitting.contains)
            let corrections = pairs.filter(\.corrected).map { String(Labeller.fingerprint($0.id, target: $0.target, model: cleanupModel.revision)) }
            if ready(model, corrections), pairs.contains(where: { $0.heldOut && !$0.corrected }) {
                trainingIDs = Set(pairs.map(\.id))
                let start = Date.now
                trainingNote = "Checking cleanup…"
                let result = await cleaner.actor.learn(from: pairs.map {
                    .init(input: $0.input, target: $0.target, id: $0.id, heldOut: $0.heldOut, corrected: $0.corrected)
                }, shouldStop: stop)
                finish(model, start: start, corrections: corrections, result: result)
            }
        }
        trainingNote = nil
        if !automatic && previous == trainingRuns.first?.start {
            trainingNote = "Training needs corrections and untouched dictations that fit the model, with some of each reserved for testing."
        }
    }

    /// A correction that is removed or reclassified must stop influencing dictation immediately.
    private func forgetSpeech(records: Set<UUID> = [], words: Set<String> = []) {
        let count = speechProfile.count
        speechProfile.remove(records: records)
        speechProfile.forget(words)
        if count != speechProfile.count {
            do { try audio.saveProfile(JSONEncoder().encode(speechProfile)) }
            catch { log.error("Could not update the local speech profile") }
        }
    }

    func deleteLearningData() {
        store.clearLearningData()
        speechProfile = SpeechProfile()
        audio.removeAll()
        for model in TernModel.allCases { UserDefaults.standard.removeObject(forKey: "trained.\(model.rawValue)") }
        UserDefaults.standard.removeObject(forKey: "trained.speech")
        Task {
            do {
                try await cleaner.actor.clearAdapters()
                loadCleanup()
            } catch { trainingNote = "Could not remove all personal models." }
        }
    }

    /// The event tap needs Accessibility. Setup asks for it; after setup a toast offers the guide.
    private func waitForAccessibility() async {
        if !AXIsProcessTrusted() && isSetupDone {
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
        let raw: String
        do {
            raw = try await recognizer.transcribe(samples, profile: speechProfile)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            log.error("recognition failed: \(error.localizedDescription, privacy: .public)")
            return show(.error(.recognitionFailed(error.localizedDescription)))
        }
        guard !raw.isEmpty else {
            log.notice("recognizer returned no text")
            return show(.error(.nothingHeard))
        }
        var field = await snapshot?.value
        let appID = field?.bundleID ?? frontApp
        let style = style(for: appID)
        let cleaned = await cleaner.actor.clean(raw, style: style)
        guard !cleaned.isEmpty else { return show(.error(.nothingHeard)) }
        let cleanup = await cleaner.actor.isLoaded ? (cleaned == raw ? "unchanged" : "changed") : "not loaded yet"
        log.notice("cleanup: \(cleanup, privacy: .public)")
        // A Chromium browser shows its page's fields a couple of seconds after the first ask, so ask again.
        if field == nil { field = await Task.detached { FieldContext.snapshot() }.value }
        let smart = UserDefaults.standard.object(forKey: "smartSpacing") as? Bool ?? true
        let text = smart && field?.isSecure == false ? Refiner.join(cleaned, after: field?.before, isCommonWord: Self.isCommonWord) : cleaned
        var record = DictationRecord(app: field?.bundleID ?? appID, rawTranscript: raw, refinedText: text.trimmingCharacters(in: .whitespaces))
        if style != .natural { record.style = style }
        store.add(record)
        lastTranscript = cleaned

        // A browser that hides its fields still turns on secure input for a password one.
        if field?.isSecure == true || (field?.value == nil && IsSecureEventInputEnabled()) {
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

    /// Labels made by older rules are redone, since they decide what trains. Learned words stay as they are.
    private func relabel() async {
        for record in store.records where (record.labellerVersion ?? Labeller.version) < Labeller.version { await sort(record.id) }
    }

    /// Labels a saved edit with its recording's help, if it has one. The labels stay as they are when that fails.
    private func sort(_ id: UUID) async {
        guard let record = store.records.first(where: { $0.id == id }), let final = record.finalText, let source = record.finalSource else { return }
        // Its own task, because a new dictation cancels the one that followed this edit.
        let sorting = Task.detached(priority: .utility) { [audio, recognizer] () -> [EditSpan]? in
            let samples = audio.load(id).flatMap { try? Opus.decode($0) }
            let hearing = if let samples { try await recognizer.hear(samples) } else { Hearing?.none }
            let labels = Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: final, hearing: hearing)
            let spans = Labeller.keepingChoices(of: record.diff, in: labels)
            // Saving the same labels again would sync them over those of a Mac that has the recording.
            return hearing == nil && spans == record.diff ? nil : spans
        }
        do {
            guard let spans = try await sorting.value,
                store.records.first(where: { $0.id == id })?.finalText == final  // not edited again meanwhile
            else { return }
            store.setFinal(
                id, text: final, source: source, diff: record.confirmed == true ? spans.map(\.settled) : spans,
                labellerVersion: Labeller.version, skipReason: record.skipReason)
        } catch {
            log.error("couldn't check an edit against its recording: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sorts a saved edit, then learns from it.
    private func learn(fromEdit id: UUID, announce: Bool) async {
        let final = store.records.first { $0.id == id }?.finalText
        await sort(id)
        guard let record = store.records.first(where: { $0.id == id }), record.finalText == final else { return }  // that edit does the rest
        if record.excluded != true { learn(from: id, spans: record.diff, announce: announce) }
        if record.finalSource == .history { vouch(for: id) }
        countReverts(in: id)
        account.share(id)
    }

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
            await self?.settle(id, result, kind: field.kind)
        }
    }

    private func settle(_ id: UUID, _ result: EditTracker.Result, kind: FieldKind) async {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        let final = result.final.map { Labeller.withoutAppended(pasted: record.refinedText, final: $0) }
        let spans = final.map { Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: $0) } ?? []
        store.setFinal(
            id, text: final, source: .field, diff: spans, labellerVersion: Labeller.version, fieldKind: kind,
            skipReason: result.skipReason)
        // An edit made in Glide's history meanwhile outranks this one, and has been learned from.
        guard store.records.first(where: { $0.id == id })?.finalSource != .history else { return }
        await learn(fromEdit: id, announce: true)
        let sorted = store.records.first { $0.id == id }?.diff ?? []
        log.notice("""
            tracked \(kind.rawValue, privacy: .public): \(result.outcome?.rawValue ?? result.skipReason?.rawValue ?? "", privacy: .public), \
            \(sorted.count) spans \(sorted.map { $0.unclear == true ? "unclear" : $0.kind.rawValue }.joined(separator: " "), privacy: .public)
            """)
    }

    /// A boosted word the user changed back counts against it; enough of those pause it (Labeller.doubt).
    private func countReverts(in id: UUID) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        for entryID in Labeller.reverts(of: store.dictionary, in: record) {
            guard var entry = store.dictionary.first(where: { $0.id == entryID }), entry.revertedIn?.contains(id) != true else { continue }
            entry.revertedIn = (entry.revertedIn ?? []) + [id]
            store.upsert(entry)
        }
    }

    /// Training's "Keep Word": boosted again, and its count of changes back starts over.
    func keepWord(_ entry: DictionaryEntry) {
        var entry = entry
        (entry.confirmed, entry.revertedIn) = (true, nil)
        store.upsert(entry)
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
    private static func audioKey() -> SymmetricKey {
        let keychain = Keychain(service: "com.ghentilabs.glide")
        if let data = keychain.data("audioKey"), data.count == 32 { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        keychain.set(key.withUnsafeBytes { Data($0) }, "audioKey")
        return key
    }

    private func skip(_ id: UUID, _ reason: SkipReason) {
        store.setFinal(id, text: nil, source: .field, diff: [], labellerVersion: Labeller.version, skipReason: reason)
    }

    /// The user's own fix in history. It replaces what the tracker saw, and takes back words learned from the old version.
    func correct(_ id: UUID, to text: String) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        let labels = Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: text)
        let spans = Labeller.keepingChoices(of: record.diff, in: labels)
        store.forgetWords(learnedFrom: id)
        store.setFinal(id, text: text, source: .history, diff: spans, labellerVersion: Labeller.version)
        Task { await learn(fromEdit: id, announce: false) }
    }

    /// "Looks Right": the user agrees with why each part changed, so its misheard words are taught, including ones found
    /// only when older fixes were sorted again.
    func confirm(_ id: UUID) {
        guard let record = store.records.first(where: { $0.id == id }), record.excluded != true else { return }
        store.confirm(id)
        learn(from: id, spans: record.diff.map(\.agreed), announce: false)
        vouch(for: id)
    }

    /// The user picked why one part of a fix changed. It teaches that part's word, or takes it back unless another fix teaches it too.
    func decide(_ id: UUID, change: Int, _ cause: EditSpan.Cause) {
        guard let before = store.records.first(where: { $0.id == id })?.diff, before.indices.contains(change) else { return }
        store.decide(id, change: change, cause)
        if cause != .misheard, before[change].cause == .misheard { takeBack(before[change], from: id) }
        guard let record = store.records.first(where: { $0.id == id }), record.excluded != true else { return }
        learn(from: id, spans: [record.diff[change]], announce: false)
        vouch(for: id)
        account.share(id)
    }

    private func takeBack(_ span: EditSpan, from id: UUID) {
        guard let (word, heard, _) = Labeller.vocabulary(from: [span], isCommonWord: Self.isCommonWord).first,
            var entry = store.dictionary.first(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame })
        else { return }
        let isTaught = { (heard: String?) in
            Labeller.isTaught(word, from: heard, besides: id, in: self.store.records, isCommonWord: Self.isCommonWord)
        }
        // A word learned from a dictation that has since been deleted stays: nothing here says it was wrong.
        let isFromHistory = store.records.contains { $0.id == entry.record }
        if entry.source == .learned, isFromHistory, !isTaught(nil) {
            store.remove(entries: [entry.id])
        } else if !isTaught(heard) {
            entry.heardAs.removeAll { $0.caseInsensitiveCompare(heard) == .orderedSame }
            store.upsert(entry)
        }
    }

    /// The word one part of a fix teaches when it was misheard, or nil when Glide knows it already.
    func word(taughtBy span: EditSpan) -> String? {
        Labeller.vocabulary(from: [span.decided(.misheard)], isCommonWord: Self.isCommonWord).first?.word
    }

    /// Keeps the transcript as the user now says it was, for training.
    private func vouch(for id: UUID) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        let said = Labeller.said(in: record)
        store.setSaid(id, record.diff.contains { $0.cause == .misheard } ? said : nil)
    }

    /// "Not a Correction" keeps the record out of learning and takes back what it taught.
    func setExcluded(_ id: UUID, _ excluded: Bool) {
        store.exclude(id, excluded)
        if excluded {
            store.forgetWords(learnedFrom: id)
            account.unshare(id)
        } else if let record = store.records.first(where: { $0.id == id }) {
            learn(from: id, spans: record.diff, announce: false)
            account.share(id)
        }
    }

    /// Adds the unusual words from misheard spans to the vocabulary, which boosts them from the next dictation on.
    private func learn(from id: UUID, spans: [EditSpan], announce: Bool) {
        var added: [DictionaryEntry] = []
        for (word, heard, chosen) in Labeller.vocabulary(from: spans, isCommonWord: Self.isCommonWord) {
            if var known = store.dictionary.first(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame }) {
                if !known.heardAs.contains(where: { $0.caseInsensitiveCompare(heard) == .orderedSame }) {
                    known.heardAs.append(heard)
                    store.upsert(known)
                }
                continue
            }
            var entry = DictionaryEntry(word: word, heardAs: [heard], source: .learned, record: id)
            if chosen { entry.confirmed = true }  // the user picked it, so there is nothing to doubt
            store.upsert(entry)
            added.append(entry)
        }
        // A doubted word waits on the Training page rather than being announced as learned.
        added.removeAll { Labeller.doubt($0, isCommonWord: Self.isCommonWord) != nil }
        guard announce, let first = added.first else { return }
        let ids = Set(added.map(\.id))
        bar.show(Toast(
            symbol: "sparkles", title: added.count == 1 ? "Learned \(first.word)" : "Learned \(added.count) words",
            message: added.count == 1 ? nil : added.map(\.word).joined(separator: ", "),
            actions: [.init("Undo") { [weak self] in self?.store.remove(entries: ids) }], duration: 6))
    }

    /// Only words without doubts are boosted, and never through an alias too weak to point at them.
    private func boost(_ entries: [DictionaryEntry]) {
        let entries = entries.filter { Labeller.doubt($0, isCommonWord: Self.isCommonWord) == nil }.map { entry in
            var entry = entry
            entry.heardAs.removeAll(where: Labeller.isWeakAlias)
            return entry
        }
        let active = Set(entries.map { $0.word.lowercased() })
        forgetSpeech(words: boostedWords.subtracting(active))
        boostedWords = active
        Task { [recognizer, log] in
            do { try await recognizer.setVocabulary(entries) } catch {
                log.error("vocabulary boosting unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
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

    /// Lowercase words the spell checker knows are ordinary; names and jargon keep their capital.
    static func isCommonWord(_ word: String) -> Bool {
        if let known = commonWords[word] { return known }
        let common = NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0).location == NSNotFound
        commonWords[word] = common
        return common
    }

    /// Answers the spell checker gave. Asking takes long enough to notice when a page checks every correction.
    private static var commonWords: [String: Bool] = [:]
}
