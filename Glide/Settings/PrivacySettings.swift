import AppKit
import GlideCore
import SwiftUI

struct LearningSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage("learnFromEdits") private var learn = true
    @AppStorage("keepRecordings") private var keepRecordings = true
    @State private var confirming = false
    @State private var confirmingHistory = false

    var body: some View {
        let count = app.store.records.count
        SettingsGroup(title: "Learning") {
            SwitchRow(
                title: "Learn from my edits",
                detail: "After Glide types, it reads the field until you move on, to see what you fix. Only the text Glide typed is kept. Password fields are never read.",
                isOn: $learn)
            SwitchRow(title: "Keep recordings", detail: "Glide uses saved dictations to learn your voice on this Mac. Uncorrected recordings expire after 30 days.", isOn: $keepRecordings)
        }
        SettingsGroup(title: "On this Mac") {
            SettingRow(title: "History", detail: "\(count.formatted()) \(count == 1 ? "dictation" : "dictations")") {
                Button("Clear…", role: .destructive) { confirmingHistory = true }.buttonStyle(GlideButton(secondary: true)).disabled(count == 0)
            }
            .confirmationDialog("Clear all of your dictation history?", isPresented: $confirmingHistory) {
                Button("Clear History", role: .destructive) {
                    app.store.clearHistory()
                    app.audio.removeRecordings()
                }
            } message: {
                Text("Your dictations and their recordings are deleted. This can't be undone. Learned words are kept.")
            }
            SettingRow(title: "Learning data", detail: "Learned words, correction labels, recordings and personal models.") {
                Button("Delete…", role: .destructive) { confirming = true }.buttonStyle(GlideButton(secondary: true)).disabled(app.personalization.isTraining)
            }
            .confirmationDialog("Delete what Glide has learned?", isPresented: $confirming) {
                Button("Delete Learning Data", role: .destructive) {
                    app.personalization.deleteLearningData()
                }
            } message: {
                Text("Learned words, correction labels, recordings and personal models are removed. Your history text stays.")
            }
            SettingRow(title: "Crash reports") {
                Button("Export…") { CrashReports.export() }.buttonStyle(GlideButton(secondary: true))
            }
        }
    }
}

struct SharingSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmingShareOff = false
    @State private var crashReports = Telemetry.crashReports
    @State private var usageStatistics = Telemetry.usageStatistics

    private var account: Account { app.account }

    var body: some View {
        SettingsGroup(title: "Sharing") {
            VStack(alignment: .leading, spacing: 8) {
                SwitchRow(
                    title: "Share my dictations to improve Glide",
                    detail: "A copy of each dictation, its edits and its recording, encrypted so only Ghenti's training system can read it. Names and contact details are removed from the text and your account is left out, but the recording keeps your voice. Ghenti uses these copies to train Glide's models.",
                    isOn: Binding(get: { account.sharesForTraining }, set: { on in
                        if on { Task { await account.setSharing(true) } } else { confirmingShareOff = true }
                    }))
                    .disabled(account.user == nil || account.activity != nil)
                if account.user == nil { Text("Sign in under General to turn this on.").font(Ghenti.font(12)).foregroundStyle(Tokens.muted) }
                if let problem = account.problem { Text(problem).font(Ghenti.font(12)).foregroundStyle(Ghenti.error) }
                Link("What's shared and how it's protected", destination: URL(string: "https://ghenti.com/apps/glide/privacy")!)
                    .font(Ghenti.font(12)).foregroundStyle(Tokens.tint)
            }
            .confirmationDialog("Stop sharing?", isPresented: $confirmingShareOff) {
                Button("Stop Sharing and Delete", role: .destructive) { Task { await account.setSharing(false) } }
            } message: {
                Text("Everything you shared is deleted from Ghenti.")
            }
            if Telemetry.canSendCrashReports {
                SwitchRow(title: "Send crash reports", detail: "What Glide was doing when it crashed or hung, never what you dictate.", isOn: $crashReports)
                    .onChange(of: crashReports) { _, on in Telemetry.crashReports = on }
            }
            SwitchRow(title: "Send usage statistics", detail: "Which features get used, with no account or device ID, never what you dictate.", isOn: $usageStatistics)
                .onChange(of: usageStatistics) { _, on in Telemetry.usageStatistics = on }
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
