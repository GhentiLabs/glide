import AppKit
import AudioCapture
import Cleaner
import CoreAudio
import GlideCore
import HotkeyEngine
import Recognizer
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    enum Tab: Int, CaseIterable {
        case dictation, privacy, general

        var title: String {
            switch self {
            case .dictation: "Dictation"
            case .privacy: "Privacy"
            case .general: "General"
            }
        }
    }

    /// Stored so the account in the sidebar can open its own tab.
    @AppStorage("settingsTab") private var tab = Tab.dictation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    PageHeading(title: "Settings")
                    PageTabs(titles: Tab.allCases.map(\.title), selection: Binding { tab.rawValue } set: { tab = Tab(rawValue: $0) ?? .dictation })
                }
                switch tab {
                case .dictation:
                    CleanupSettings()
                    InputSettings()
                    StyleSettings()
                    TextSettings()
                case .privacy:
                    LearningSettings()
                    SharingSettings()
                case .general:
                    GhentiSettings()
                    AppSettings()
                }
            }
            .pageInsets().frame(maxWidth: Tokens.contentWidth).frame(maxWidth: .infinity)
        }
    }
}

// MARK: Rows

/// A titled card, with a line between its rows.
private struct SettingsGroup<Rows: View>: View {
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title)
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

/// The mark on the picked one of several.
private struct RadioMark: View {
    let on: Bool

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 16, weight: on ? .regular : .light))
            .foregroundStyle(on ? Tokens.tint : Tokens.muted.opacity(0.6))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

private extension View {
    /// Runs when the page goes, or the user turns to another app.
    func onLeave(_ action: @escaping () -> Void) -> some View {
        onDisappear(perform: action)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in action() }
    }
}

// MARK: Cleanup model

/// The three Tern models side by side, under the ribbon their cards carry on Hugging Face.
private struct CleanupSettings: View {
    @Environment(AppModel.self) private var app
    @State private var downloaded: Set<TernModel> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Cleanup model")
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Tern").font(Ghenti.font(34, .medium)).tracking(-1.4)
                    Text("v1.0").font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                .padding(.horizontal, 18).frame(height: 116)
                .background { SoundRibbon().padding(.leading, 140) }
                .background(Tokens.well)
                Divider()
                HStack(spacing: 0) {
                    ForEach([TernModel.small, .compact, .full], id: \.self) { model in
                        ModelOption(model: model, isDownloaded: downloaded.contains(model))
                        if model != .full { Divider() }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack(spacing: 14) {
                    Text(app.dictation.cleanupModel.source).foregroundStyle(Tokens.muted)
                    Spacer(minLength: 0)
                    Link("Model card", destination: app.dictation.cleanupModel.page).foregroundStyle(Tokens.tint)
                }
                .font(Ghenti.font(12)).padding(.horizontal, 18).frame(height: 42)
            }
            .clipShape(RoundedRectangle(cornerRadius: Tokens.cardRadius))
            .card(padding: 0)
        }
        // A finished download shows up when the model is ready.
        .task(id: app.dictation.cleanupReady) { downloaded = Set(TernModel.allCases.filter(\.isDownloaded)) }
    }
}

private struct ModelOption: View {
    let model: TernModel
    let isDownloaded: Bool
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    private var picked: Bool { app.dictation.cleanupModel == model }
    private var size: String { model.downloadSize.formatted(.byteCount(style: .file)) }

    var body: some View {
        Button { if !picked { app.dictation.pickCleanup(model) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    RadioMark(on: picked)
                    Text(model.name).font(Ghenti.font(15, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(model.memory).font(.system(size: 23, weight: .medium, design: .serif)).monospacedDigit()
                    Text("GB of memory").font(Ghenti.font(12)).foregroundStyle(Tokens.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.top, 14)
                Text(model.detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                Spacer(minLength: 14)
                status.font(Ghenti.font(12, .medium)).frame(height: 18)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(picked ? Tokens.tintGraphic.opacity(0.07) : hovering ? Tokens.well : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Tokens.spring, value: picked)
        .accessibilityLabel("Tern \(model.name), \(model.memory) gigabytes of memory. \(model.detail)")
        .accessibilityValue(statusText)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var statusText: String {
        guard picked else { return isDownloaded ? "Downloaded" : "Download \(size)" }
        if app.dictation.cleanupReady { return "In use" }
        return app.dictation.cleanupProblem ?? (app.dictation.cleanupProgress < 1 ? "Downloading, \(Int(app.dictation.cleanupProgress * 100))%" : "Getting ready")
    }

    @ViewBuilder private var status: some View {
        if picked, !app.dictation.cleanupReady, app.dictation.cleanupProblem == nil {
            HStack(spacing: 8) {
                if app.dictation.cleanupProgress < 1 {
                    ProgressView(value: app.dictation.cleanupProgress)
                    Text(app.dictation.cleanupProgress, format: .percent.precision(.fractionLength(0))).monospacedDigit().fixedSize()
                } else {
                    ProgressView().controlSize(.mini)
                    Text(statusText)
                }
            }
            .foregroundStyle(Tokens.muted)
        } else if picked || isDownloaded {
            Text(statusText).foregroundStyle(picked ? app.dictation.cleanupReady ? Tokens.tint : Ghenti.error : Tokens.muted)
        } else {
            Label(statusText, systemImage: "arrow.down.circle").foregroundStyle(Tokens.ink)
        }
    }
}

extension TernModel {
    var name: String {
        switch self {
        case .compact: "E2B Compact"
        case .full: "E2B"
        case .small: "0.8B"
        }
    }

    /// Gigabytes while it cleans, from Tern's model cards.
    var memory: String {
        switch self {
        case .compact: 2.3.formatted()
        case .full: 4.6.formatted()
        case .small: 0.5.formatted()
        }
    }

    @MainActor var detail: String {
        let detail = switch self {
        case .compact: "Better with numbers said as words."
        case .full: "Full precision. Can be slow with 16 GB or less."
        case .small: "Uses less memory. Gets more spoken numbers wrong."
        }
        return self == Dictation.standardCleanup ? "Recommended for this Mac. " + detail : detail
    }

    var source: String { self == .small ? "Tuned from Qwen3.5. Apache 2.0." : "Tuned from Google’s Gemma 4. Apache 2.0." }
}

// MARK: Microphone and shortcuts

/// Two cards of the same height, or one above the other where there's no room.
private struct InputSettings: View {
    @State private var wide = true

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(spacing: 28))
        layout {
            MicrophoneSettings()
            ShortcutSettings()
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Bool.self) { $0.size.width > 640 } action: { wide = $0 }
    }
}

private struct MicrophoneSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        // A microphone that's been unplugged leaves Glide on the default one.
        let picked = app.dictation.microphones.first { $0.id == app.dictation.microphoneID }?.id ?? ""
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Microphone")
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    LiveWave(bar: app.bar, live: app.dictation.micTesting, count: 32, height: 44).frame(maxWidth: .infinity, alignment: .leading)
                    if app.dictation.hasMicrophone {
                        Button(app.dictation.micTesting ? "Stop" : "Test") { app.dictation.micTesting ? app.dictation.stopMicTest() : app.dictation.startMicTest() }
                            .buttonStyle(GlideButton(secondary: !app.dictation.micTesting))
                    } else {
                        Button("Allow", action: app.dictation.requestMicrophone).buttonStyle(GlideButton())
                    }
                }
                .padding(.horizontal, 18).frame(height: 76)
                Divider()
                VStack(spacing: 2) {
                    MicrophoneOption(name: "System default", detail: AudioRecorder.defaultName, symbol: "gearshape", picked: picked.isEmpty) { pick("") }
                    ForEach(app.dictation.microphones) { microphone in
                        MicrophoneOption(name: microphone.name, symbol: microphone.symbol, picked: picked == microphone.id) { pick(microphone.id) }
                    }
                }
                .padding(8)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .card(padding: 0)
        }
        .frame(maxWidth: .infinity)
        .task {
            app.dictation.refreshMicrophones()
            for await _ in AudioRecorder.changes { app.dictation.refreshMicrophones() }
        }
        // Dictation waits while a test runs, so one must not outlast the page.
        .onLeave(app.dictation.stopMicTest)
    }

    private func pick(_ id: String) {
        app.dictation.microphoneID = id
        guard app.dictation.micTesting else { return }
        app.dictation.stopMicTest()
        app.dictation.startMicTest()
    }
}

private struct MicrophoneOption: View {
    let name: String
    var detail: String?
    let symbol: String
    let picked: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(picked ? Tokens.tint : Tokens.muted).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1)
                    if let detail { Text(detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted).lineLimit(1) }
                }
                Spacer(minLength: 8)
                RadioMark(on: picked)
            }
            .padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 38)
            .background(picked ? Tokens.tintGraphic.opacity(0.07) : hovering ? Tokens.well : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

private extension Microphone {
    var symbol: String {
        if name.localizedCaseInsensitiveContains("AirPods") { return "airpods" }
        return switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: "iphone"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: "waveform"
        default: "mic"
        }
    }
}

private struct ShortcutSettings: View {
    @Environment(AppModel.self) private var app
    /// The one waiting for keys.
    @State private var picking: Shortcuts.Action?
    @State private var held: [String] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Shortcuts")
            VStack(spacing: 0) {
                ForEach(Shortcuts.Action.allCases, id: \.self) { action in
                    row(action).padding(.horizontal, 18).frame(minHeight: 62, maxHeight: 84)
                    if action != .cancel { Divider().padding(.horizontal, 18) }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .card(padding: 0)
        }
        .frame(maxWidth: .infinity)
        .onLeave(stop)
        // Every key is Glide's while it waits, so it doesn't wait for long.
        .task(id: picking) {
            guard picking != nil, (try? await Task.sleep(for: .seconds(15))) != nil else { return }
            stop()
        }
    }

    private func row(_ action: Shortcuts.Action) -> some View {
        let shortcut = app.dictation.shortcuts[action]
        let isPicking = picking == action
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(action.title)
                if isPicking, let problem {
                    Text(problem).font(Ghenti.font(12)).foregroundStyle(Ghenti.error)
                } else if let detail = detail(action) {
                    Text(detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isPicking, shortcut != Shortcuts()[action] {
                Button(action == .handsFree ? "Remove" : "Reset", systemImage: action == .handsFree ? "xmark" : "arrow.counterclockwise") { app.dictation.resetShortcut(action) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Tokens.muted)
                    .help(action == .handsFree ? "Remove this shortcut" : "Go back to \(Shortcuts()[action]?.label ?? "")")
            }
            Button { isPicking ? stop() : pick(action) } label: {
                if isPicking {
                    if held.isEmpty { Text("Press keys").foregroundStyle(Tokens.tint).padding(.horizontal, 6) } else { KeyCaps(keys: held) }
                } else if let shortcut {
                    KeyCaps(keys: shortcut.keys)
                } else {
                    Text("Add").foregroundStyle(Tokens.muted)
                }
            }
            .buttonStyle(ShortcutField(active: isPicking))
            .disabled(!app.dictation.hasAccessibility)
            .help(app.dictation.hasAccessibility ? isPicking ? "Cancel" : "Change" : "Glide needs Accessibility first")
            .accessibilityLabel(isPicking ? "Press the new shortcut for \(action.title)" : "Change \(action.title), \(shortcut?.label ?? "no shortcut")")
        }
    }

    private func detail(_ action: Shortcuts.Action) -> String? {
        switch action {
        case .dictate: "Hold it while you speak"
        case .handsFree: app.dictation.shortcuts.handsFree == nil ? "Double-tap \(app.dictation.shortcuts.dictate.label), press again to stop" : "Or double-tap \(app.dictation.shortcuts.dictate.label)"
        case .pasteLast, .cancel: nil
        }
    }

    private func pick(_ action: Shortcuts.Action) {
        stop()
        guard app.dictation.pickShortcut({ press in pressed(press, for: action) }) else { return }
        picking = action
    }

    private func stop() {
        guard picking != nil else { return }
        app.dictation.pickShortcut(nil)
        (picking, held, problem) = (nil, [], nil)
    }

    private func pressed(_ press: HotkeyListener.Press, for action: Shortcuts.Action) {
        guard picking == action else { return }
        switch press {
        case .holding(let flags):
            held = Shortcut.keys(for: flags)
            if !held.isEmpty { problem = nil }
        case .shortcut(.escape) where action != .cancel:
            stop()
        case .shortcut(let shortcut):
            held = []
            do {
                try app.dictation.setShortcut(action, to: shortcut)
                stop()
            } catch {
                problem = switch error {
                case .needsModifier: "Add ⌃, ⌥, ⌘ or fn"
                case .needsKey: "Add another key"
                case .paste: "Glide uses ⌘V to paste"
                case .used(let other): "\(shortcut.label) is already for \(other.title)"
                }
            }
        }
    }
}

private extension Shortcuts.Action {
    var title: String {
        switch self {
        case .dictate: "Dictate"
        case .handsFree: "Hands-free"
        case .pasteLast: "Paste last dictation"
        case .cancel: "Cancel"
        }
    }
}

private struct KeyCaps: View {
    let keys: [String]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Tokens.ink)
                    .padding(.horizontal, 7).frame(minWidth: 26).frame(height: 24)
                    .background(Tokens.raised, in: shape)
                    .overlay(shape.strokeBorder(Tokens.ink.opacity(0.1)))
                    .shadow(color: .black.opacity(0.14), radius: 0.5, y: 1)
            }
        }
    }
}

/// The well a shortcut sits in. It takes the tint while it waits for keys.
private struct ShortcutField: ButtonStyle {
    let active: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        configuration.label.font(Ghenti.font(13, .medium))
            .padding(.horizontal, 6).frame(minWidth: 52, minHeight: 36).fixedSize()
            .background(active ? Tokens.tintGraphic.opacity(0.08) : Tokens.well, in: shape)
            .overlay(shape.strokeBorder(active ? Tokens.tint : hovering ? Tokens.ink.opacity(0.35) : .clear, lineWidth: active ? 1.5 : 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(Tokens.spring, value: active)
    }
}

// MARK: The rest

private struct StyleSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
        let ids = Set(app.store.records.compactMap(\.app) + running + Array(app.personalization.styles.keys)).subtracting([Bundle.main.bundleIdentifier ?? ""])
        let apps = ids.map { (id: $0, name: InstalledApp.find($0)?.name ?? $0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        SettingsGroup(title: "Writing style") {
            SettingRow(title: "Style by app", detail: "Natural keeps your wording. Formal and Casual adjust the tone in the apps you choose.") {
                Menu("Choose App") {
                    ForEach(apps, id: \.id) { item in
                        Menu(item.name) { picker(item.id, name: item.name).pickerStyle(.inline) }
                    }
                }
            }
            ForEach(apps.filter { app.personalization.style(for: $0.id) != .natural }, id: \.id) { item in
                SettingRow(title: item.name) { picker(item.id, name: item.name).labelsHidden() }
            }
        }
    }

    private func picker(_ id: String, name: String) -> some View {
        Picker("Style for \(name)", selection: Binding(get: { app.personalization.style(for: id) }, set: { style in
            app.personalization.styles[id] = style == .natural ? nil : style.rawValue
        })) {
            ForEach(WritingStyle.allCases, id: \.self) { style in
                Text(style.rawValue.capitalized).tag(style)
            }
        }
    }
}

private struct TextSettings: View {
    @AppStorage("duckAudio") private var duck = true
    @AppStorage("smartSpacing") private var smartSpacing = true
    @AppStorage("spokenQuotes") private var spokenQuotes = false
    @AppStorage("soundsEnabled") private var sounds = true

    var body: some View {
        SettingsGroup(title: "Text and sound") {
            SwitchRow(title: "Fit text to the cursor", detail: "Adds a space and matches capitals to the text already there.", isOn: $smartSpacing)
            SwitchRow(title: "Spoken quotation marks", detail: "Say “quote unquote” before a short phrase at the end of a sentence to put it in quotes.", isOn: $spokenQuotes)
            SwitchRow(title: "Lower other audio while dictating", isOn: $duck)
            SwitchRow(title: "Play sounds", isOn: $sounds)
        }
    }
}

private struct LearningSettings: View {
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
                Button("Clear History", role: .destructive) { app.store.clearHistory() }
            } message: {
                Text("This can't be undone. Learned words are kept.")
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

private struct SharingSettings: View {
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
            SwitchRow(title: "Send crash reports", detail: "What Glide was doing when it crashed or hung, never what you dictate.", isOn: $crashReports)
                .onChange(of: crashReports) { _, on in Telemetry.crashReports = on }
            SwitchRow(title: "Send usage statistics", detail: "Which features get used, with no account or device ID, never what you dictate.", isOn: $usageStatistics)
                .onChange(of: usageStatistics) { _, on in Telemetry.usageStatistics = on }
        }
    }
}

private struct GhentiSettings: View {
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
                title: app.dictation.modelFailed ? "Speech model failed to load" : "Speech model",
                detail: SpeechRecognizer.attribution + " CC BY 4.0."
            ) {
                if app.dictation.modelFailed {
                    Button("Try Again", action: app.dictation.retryModel).buttonStyle(GlideButton(secondary: true))
                } else if let progress = app.dictation.modelProgress {
                    ProgressView(value: progress).frame(width: 120).accessibilityLabel("Loading")
                } else {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([SpeechRecognizer.modelDirectory]) }
                        .buttonStyle(GlideButton(secondary: true))
                }
            }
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
