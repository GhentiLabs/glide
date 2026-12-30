import AppKit
import GlideCore
import Recognizer
import ServiceManagement
import SwiftUI

struct GhentiSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmingSyncOff = false

    private var account: Account { app.account }

    var body: some View {
        SettingsGroup(title: "Account") {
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
        }
    }
}

struct AppSettings: View {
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
                title: app.dictation.modelFailed ? "Speech model failed to load" : "Speech model",
                detail: SpeechRecognizer.attribution + " CC BY 4.0."
            ) {
                if app.dictation.modelFailed {
                    Button("Try Again", action: app.dictation.retryModel).buttonStyle(GlideButton(secondary: true))
                } else if let progress = app.dictation.modelProgress {
                    ProgressView(value: progress < 1 ? progress : nil).frame(width: 120).accessibilityLabel(progress < 1 ? "Downloading" : "Loading")
                } else {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([SpeechRecognizer.modelDirectory]) }
                        .buttonStyle(GlideButton(secondary: true))
                }
            }
        }
    }
}
