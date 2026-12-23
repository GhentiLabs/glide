import AppKit
import Cleaner
import Recognizer
import ServiceManagement
import GlideCore
import SwiftUI

/// Every setting on one page, in groups.
struct SettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                PageHeading(title: "Settings")
                DictationSettings()
                ShortcutSettings()
                LearningSettings()
                GhentiSettings()
                PrivacySettings()
                AppSettings()
            }
            .pageInsets().frame(maxWidth: Tokens.contentWidth).frame(maxWidth: .infinity)
        }
    }
}

/// A group's name beside its card, or above it where there's no room.
private struct SettingsGroup<Rows: View>: View {
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) {
                heading.padding(.top, 16).frame(width: 110, alignment: .leading)
                card.frame(idealWidth: 480, maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                card
            }
        }
    }

    private var heading: some View { Text(title).font(Ghenti.font(15, .medium)).accessibilityAddTraits(.isHeader) }

    private var card: some View {
        VStack(spacing: 0) {
            Group(subviews: rows) { rows in
                ForEach(rows) { row in
                    row.padding(.horizontal, 18).padding(.vertical, 13)
                    if row.id != rows.last?.id { Divider().padding(.horizontal, 18) }
                }
            }
        }
        .card(padding: 0)
    }
}

/// What a setting is on the left, its control on the right edge.
private struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let detail { Text(detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control.fixedSize()
        }
        .frame(minHeight: 24)
    }
}

private struct SwitchRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) { Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
}

private struct DictationSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage("duckAudio") private var duck = true
    @AppStorage("smartSpacing") private var smartSpacing = true
    @AppStorage("soundsEnabled") private var sounds = true

    var body: some View {
        @Bindable var app = app
        SettingsGroup(title: "Dictation") {
            SettingRow(title: "Microphone") {
                Picker("Microphone", selection: $app.microphoneID) {
                    Text("System Default").tag("")
                    ForEach(app.microphones) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            SwitchRow(title: "Lower other audio while dictating", isOn: $duck)
            SwitchRow(title: "Fit text to the cursor", detail: "Adds a space and matches capitals to the text already there.", isOn: $smartSpacing)
            SwitchRow(title: "Play sounds", isOn: $sounds)
        }
        .onAppear { app.refreshMicrophones() }
    }
}

private struct ShortcutSettings: View {
    var body: some View {
        SettingsGroup(title: "Shortcuts") {
            SettingRow(title: "Dictate", detail: "Hold it while you speak.") { Keycap("fn") }
            SettingRow(title: "Dictate hands-free", detail: "Double-tap it, then press it again to stop.") {
                HStack(spacing: 5) {
                    Keycap("fn")
                    Keycap("fn")
                }
            }
            SettingRow(title: "Paste last dictation") { Keycap("⌃ ⌘ V") }
            SettingRow(title: "Cancel") { Keycap("esc") }
        }
    }
}

private struct LearningSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage("learnFromEdits") private var learn = true
    @AppStorage("keepRecordings") private var keepRecordings = true
    @State private var confirming = false

    var body: some View {
        SettingsGroup(title: "Learning") {
            SwitchRow(
                title: "Learn from my edits",
                detail: "After Glide types, it reads the field until you move on, to see what you fix. Only the text Glide typed is kept. Password fields are never read.",
                isOn: $learn)
            SwitchRow(title: "Keep recordings", detail: "Recordings you didn't correct are deleted after 30 days.", isOn: $keepRecordings)
            SettingRow(title: "Learning data", detail: "Learned words, correction labels and recordings.") {
                Button("Delete…", role: .destructive) { confirming = true }.buttonStyle(GlideButton(secondary: true))
            }
            .confirmationDialog("Delete what Glide has learned?", isPresented: $confirming) {
                Button("Delete Learning Data", role: .destructive) {
                    app.store.clearLearningData()
                    app.audio.removeAll()
                }
            } message: {
                Text("Every word, correction label and recording goes. Your history text stays.")
            }
        }
    }
}

private struct GhentiSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmingSyncOff = false
    @State private var confirmingShareOff = false

    private var account: Account { app.account }

    var body: some View {
        SettingsGroup(title: "Ghenti") {
            VStack(alignment: .leading, spacing: 8) {
                if let user = account.user {
                    SettingRow(title: user.name ?? "Ghenti account", detail: user.email) {
                        Button("Sign Out") { Task { await account.signOut() } }.buttonStyle(GlideButton(secondary: true))
                    }
                } else {
                    SettingRow(title: "Ghenti account", detail: "Not signed in") {
                        Button("Sign In…") { app.open("ghenti") }.buttonStyle(GlideButton())
                    }
                }
                if let problem = account.problem { Text(problem).font(Ghenti.font(12)).foregroundStyle(Ghenti.error) }
            }

            SwitchRow(
                title: "Sync across my devices",
                detail: "Text, edits and recordings, encrypted with your Ghenti vault key. With your vault set to Only me, nobody but you can read them.",
                isOn: Binding(get: { account.syncEnabled }, set: { on in
                    if on { Task { await account.setSync(true) } } else { confirmingSyncOff = true }
                }))
                .disabled(account.user == nil || account.activity != nil)
                .confirmationDialog("Turn off sync?", isPresented: $confirmingSyncOff) {
                    Button("Turn Off and Delete from Ghenti", role: .destructive) { Task { await account.setSync(false, deleteFromGhenti: true) } }
                    Button("Turn Off") { Task { await account.setSync(false) } }
                } message: {
                    Text("Your dictations stay on this Mac either way. Deleting also removes them from your other devices' sync.")
                }
            if account.syncEnabled {
                if account.hasKey {
                    SettingRow(title: "Last synced", detail: account.lastSync.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet") {
                        Button("Sync Now") { Task { await account.syncNow() } }.buttonStyle(GlideButton(secondary: true))
                    }
                } else {
                    SettingRow(title: "Vault locked") {
                        Button("Unlock…") { Task { await account.unlock() } }.buttonStyle(GlideButton(secondary: true))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SwitchRow(
                    title: "Share my dictations to improve Glide",
                    detail: "A copy of each dictation, its edits and its recording, encrypted so only Ghenti's training system can read it. Names and contact details are removed from the text and your account is left out, but the recording keeps your voice. Ghenti uses these copies to train Glide's models.",
                    isOn: Binding(get: { account.sharesForTraining }, set: { on in
                        if on { Task { await account.setSharing(true) } } else { confirmingShareOff = true }
                    }))
                    .disabled(account.user == nil || account.activity != nil)
                Link("What's shared and how it's protected", destination: URL(string: "https://ghenti.com/apps/glide/privacy")!)
                    .font(Ghenti.font(12)).foregroundStyle(Tokens.tint)
            }
            .confirmationDialog("Stop sharing?", isPresented: $confirmingShareOff) {
                Button("Stop Sharing and Delete", role: .destructive) { Task { await account.setSharing(false) } }
            } message: {
                Text("Everything you shared is deleted from Ghenti.")
            }
        }
    }
}

private struct PrivacySettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirming = false
    @State private var crashReports = Telemetry.crashReports
    @State private var usageStatistics = Telemetry.usageStatistics

    var body: some View {
        let count = app.store.records.count
        SettingsGroup(title: "Privacy") {
            SettingRow(title: "History", detail: "\(count.formatted()) \(count == 1 ? "dictation" : "dictations") on this Mac") {
                Button("Clear…", role: .destructive) { confirming = true }.buttonStyle(GlideButton(secondary: true)).disabled(count == 0)
            }
            .confirmationDialog("Clear all of your dictation history?", isPresented: $confirming) {
                Button("Clear History", role: .destructive) { app.store.clearHistory() }
            } message: {
                Text("This can't be undone. Learned words are kept.")
            }
            SwitchRow(title: "Send crash reports", detail: "What Glide was doing when it crashed or hung, never what you dictate.", isOn: $crashReports)
                .onChange(of: crashReports) { _, on in Telemetry.crashReports = on }
            SwitchRow(title: "Send usage statistics", detail: "Which features get used, with no account or device ID, never what you dictate.", isOn: $usageStatistics)
                .onChange(of: usageStatistics) { _, on in Telemetry.usageStatistics = on }
            SettingRow(title: "Crash reports on this Mac") {
                Button("Export…") { CrashReports.export() }.buttonStyle(GlideButton(secondary: true))
            }
        }
    }
}

private struct AppSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(Updates.self) private var updates
    @AppStorage("offerCallRecording") private var prompts = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        SettingsGroup(title: "App") {
            SettingRow(title: "Glide \(version)", detail: updates.lastCheck.map { "Checked for updates \($0.formatted(.relative(presentation: .named)))" }) {
                if let ready = updates.ready {
                    Button("Restart to Update to \(ready)") { updates.installNow() }.buttonStyle(GlideButton())
                } else {
                    Button("Check for Updates…") { updates.check() }.buttonStyle(GlideButton(secondary: true)).disabled(!updates.canCheck)
                }
            }
            SwitchRow(title: "Open at login", isOn: $openAtLogin)
                .onChange(of: openAtLogin) { _, on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    openAtLogin = SMAppService.mainApp.status == .enabled
                }
            SwitchRow(title: "Offer to record when a call starts", isOn: $prompts)
            SettingRow(title: "Setup") { Button("Review…") { app.open("setup") }.buttonStyle(GlideButton(secondary: true)) }
            SettingRow(
                title: app.modelFailed ? "Speech model failed to load" : "Speech model",
                detail: SpeechRecognizer.attribution + " CC BY 4.0."
            ) {
                if app.modelFailed {
                    Button("Try Again", action: app.retryModel).buttonStyle(GlideButton(secondary: true))
                } else if let progress = app.modelProgress {
                    ProgressView(value: progress).frame(width: 120).accessibilityLabel("Loading")
                } else {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([SpeechRecognizer.modelDirectory]) }
                        .buttonStyle(GlideButton(secondary: true))
                }
            }
            SettingRow(title: "Cleanup model", detail: app.cleanupModel.detail) {
                HStack(spacing: 12) {
                    if !app.cleanupReady {
                        Text(app.cleanupProblem ?? (app.cleanupProgress < 1 ? "Downloading, \(Int(app.cleanupProgress * 100))%" : "Getting ready"))
                            .monospacedDigit().foregroundStyle(Tokens.muted)
                    }
                    Picker("Cleanup model", selection: Binding { app.cleanupModel } set: { app.pickCleanup($0) }) {
                        ForEach(TernModel.allCases, id: \.self) { Text("\($0.name), \($0.downloadSize.formatted(.byteCount(style: .file)))").tag($0) }
                    }
                    .labelsHidden()
                    .disabled(app.isTraining)
                }
            }
        }
    }
}

private extension TernModel {
    var name: String {
        switch self {
        case .compact: "Tern E2B Compact"
        case .full: "Tern E2B"
        case .small: "Tern 0.8B"
        }
    }

    var detail: String {
        switch self {
        case .compact: "Tern v1.0, tuned from Google’s Gemma 4. Takes 2.3 GB of memory. Apache 2.0."
        case .full: "Tern v1.0, tuned from Google’s Gemma 4. Takes 4.6 GB of memory, and can be slow on Macs with 16 GB or less. Apache 2.0."
        case .small: "Tern v1.0, tuned from Qwen3.5. Can train on your corrections. Gets more numbers wrong when they’re said as words. Apache 2.0."
        }
    }
}

@MainActor enum CrashReports {
    static func export() {
        let fm = FileManager.default
        let logs = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        do {
            let reports = try fm.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.isRegularFileKey]).filter {
                $0.lastPathComponent.contains(/^Glide[-_]\d{4}-\d{2}-\d{2}.*\.(ips|crash)$/)
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
            guard !reports.isEmpty else {
                let alert = NSAlert()
                alert.messageText = "No Glide crash reports found"
                alert.informativeText = "macOS doesn’t create a report for every unexpected exit."
                alert.runModal()
                return
            }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "Export"
            panel.message = "Save \(reports.count) Glide crash report(s) locally. Reports may include personal details. Review them before sharing."
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let destination = folder.appendingPathComponent("Glide Crash Reports \(Int(Date.now.timeIntervalSince1970))")
            try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for file in reports { try fm.copyItem(at: file, to: destination.appendingPathComponent(file.lastPathComponent)) }
            NSWorkspace.shared.open(destination)
        } catch {
            NSApp.presentError(error)
        }
    }
}
