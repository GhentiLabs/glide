import AppKit
import CryptoKit
import GlideCore
import Observation
import Overlay
import Recognizer
import Store

@MainActor @Observable
final class AppModel {
    let store = Store(directory: Store.defaultDirectory)
    let audio = AudioStore(directory: AudioStore.defaultDirectory, key: AppModel.audioKey())
    let account: Account
    let bar = BarModel()
    let dictation: Dictation
    let personalization: Personalization
    let calls: MeetingController
    let player: RecordingPlayer
    var showsCorrections = false
    private(set) var lastApp: NSRunningApplication?
    @ObservationIgnored var openWindow: (String) -> Void = { _ in }

    init() {
        let recognizer = SpeechRecognizer(isCommonWord: { await Personalization.isCommonWord($0) })
        account = Account(store: store, audio: audio)
        player = RecordingPlayer(audio: audio, recognizer: recognizer)
        personalization = Personalization(store: store, audio: audio, recognizer: recognizer, account: account, bar: bar)
        dictation = Dictation(store: store, audio: audio, recognizer: recognizer, personalization: personalization, bar: bar)
        calls = MeetingController(dictation: dictation, bar: bar)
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
        bar.onOpenSettings = { [weak self] in self?.openSettings() }
        calls.openMain = { [weak self] in self?.open("main") }
        dictation.onReady = { [weak calls] in calls?.transcribeWaitingMeetings() }
        store.onRecordsChange = { [weak account] in account?.recordsChanged($0, deleted: $1) }
        audio.prune(store.records)
        Telemetry.start()
        Telemetry.event("app_launched")
        personalization.scheduleLearning { [weak self] in
            guard let self, calls.meeting == nil, calls.transcribing.isEmpty, dictation.modelProgress == nil, !dictation.recording else { return }
            await personalization.train(automatic: true)
        }
        Task { await calls.watchForCalls() }
        await dictation.launch()
    }

    private static func audioKey() -> SymmetricKey {
        let keychain = Keychain(service: "com.ghentilabs.glide")
        if let data = keychain.data("audioKey"), data.count == 32 { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        keychain.set(key.withUnsafeBytes { Data($0) }, "audioKey")
        return key
    }
}
