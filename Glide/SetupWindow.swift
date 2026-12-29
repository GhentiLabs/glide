import GlideCore
import HotkeyEngine
import Overlay
import SwiftUI

/// First run: six steps in one fixed frame. Each shows one thing to try before continuing.
struct SetupWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0

    var body: some View {
        Group {
            switch step {
            case 0: PermissionsStep { step = 1 }
            case 1: MicrophoneStep { step = 2 }
            case 2: HotkeyStep { step = 3 }
            case 3: MeetingStep { step = 4 }
            case 4: GhentiStep { step = 5 }
            default: TryStep {
                UserDefaults.standard.set(true, forKey: "setupDone")
                Telemetry.event("setup_finished")
                dismissWindow(id: "setup")
                app.bar.show(Toast(
                    .tip, symbol: "waveform", title: "Glide lives here",
                    message: "Hold \(app.dictation.shortcuts.dictate.label) in any app to dictate. Drag the bar to move it.", keycap: app.dictation.shortcuts.dictate.label, duration: 9))
            }
            }
        }
        .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
        .id(step)
        .animation(Tokens.spring, value: step)
        .frame(width: 800, height: 510)
        .font(Ghenti.font(14)).foregroundStyle(Tokens.ink)
        .background {
            Tokens.canvas.overlay(RadialGradient(colors: [Tokens.tintGraphic.opacity(0.09), .clear],
                                                 center: .topTrailing, startRadius: 0, endRadius: 620))
        }
        .safeAreaInset(edge: .top, spacing: 18) {
            GeometryReader { proxy in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [Tokens.iconTop, Tokens.tintGraphic, Tokens.tint],
                                                      startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * CGFloat(step + 1) / 6)
                    }
            }
            .frame(height: 5).padding(.horizontal, 48).padding(.top, 10)
            .accessibilityHidden(true)
        }
        .tint(Tokens.tint)
        .toolbar {
            if step > 0 {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left") { step -= 1 }
                        .keyboardShortcut("[").help("Back")
                }
            }
            ToolbarItem(placement: .principal) {
                Text("Step \(step + 1) of 6").font(.callout.weight(.medium)).foregroundStyle(.secondary)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 23, height: 23)
                    Text("Glide").font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.secondary).padding(.trailing, 8)
                .accessibilityElement(children: .ignore).accessibilityLabel("Glide")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .onAppear { NSApp.activate() }
    }
}

/// The frame every step shares: title, one line of help, a stage, and actions pinned to the bottom.
private struct StepPage<Title: View, Stage: View, Footer: View>: View {
    let subtitle: String
    @ViewBuilder let title: Title
    @ViewBuilder let stage: Stage
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) { title }
                .font(Ghenti.font(26, .semibold))
                .frame(height: 34)  // a key cap in the title must not push the stage down
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(Ghenti.font(14)).foregroundStyle(Tokens.muted).padding(.top, 6)
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 28)
            HStack(spacing: 10) { footer }
                .controlSize(.large)
                .frame(height: 36)
                .padding(.top, 20)
        }
        .padding(.horizontal, 100).padding(.top, 4).padding(.bottom, 28)
        .buttonBorderShape(.capsule)
    }
}

extension StepPage where Title == Text {
    init(title: String, subtitle: String, @ViewBuilder stage: () -> Stage, @ViewBuilder footer: () -> Footer) {
        self.init(subtitle: subtitle, title: { Text(title) }, stage: stage, footer: footer)
    }
}

/// A status note set like an expression mark in a score, with a tick once the step has worked.
private struct StatusMark: View {
    let text: String
    var done = false

    var body: some View {
        HStack(spacing: 6) {
            if done { Tick().font(.body) }
            Text(text).font(.system(size: 15, design: .serif)).italic().foregroundStyle(done ? .primary : .secondary)
        }
        .animation(Tokens.spring, value: done)
        .accessibilityElement(children: .combine)
    }
}

private struct Tick: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(Tokens.tint)
            .transition(.scale(scale: 0.5).combined(with: .opacity))
            .accessibilityLabel("Done")
    }
}

/// Help for a step that isn't working, shown from the button that asks.
private struct HelpNote<Action: View>: View {
    let text: String
    @ViewBuilder let action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            action
        }
        .frame(width: 260, alignment: .leading)
        .padding(16)
    }
}

// MARK: Permissions

private struct PermissionsStep: View {
    @Environment(AppModel.self) private var app
    let next: () -> Void

    var body: some View {
        StepPage(title: "Let Glide listen and type", subtitle: "Grant both permissions to dictate into other apps.") {
            VStack(spacing: 0) {
                SetupRow(symbol: "mic.fill", title: "Microphone", detail: "For dictation and meetings you choose to record.") {
                    Grant(done: app.dictation.hasMicrophone, label: "Allow", action: app.dictation.requestMicrophone)
                }
                Divider().padding(.leading, 76)
                SetupRow(symbol: "accessibility", title: "Accessibility", detail: "Lets Glide hear your hotkey and type at your cursor.") {
                    Grant(done: app.dictation.hasAccessibility, label: "Open Settings…", action: app.dictation.guideAccessibility)
                }
                Divider().padding(.leading, 76)
                ModelRow()
            }
            .card(padding: 0)
        } footer: {
            Spacer()
            Button("Continue", action: next)
                .buttonStyle(GlideButton()).keyboardShortcut(.defaultAction)
                .disabled(!granted)
        }
    }

    private var granted: Bool { app.dictation.hasMicrophone && app.dictation.hasAccessibility }
}

private struct SetupRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 40)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Ghenti.font(15, .medium))
                Text(detail).font(Ghenti.font(13)).foregroundStyle(Tokens.muted).monospacedDigit()
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 22).frame(maxHeight: .infinity)
    }
}

/// The button that asks for a permission, replaced by a tick once it is granted.
private struct Grant: View {
    let done: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        ZStack {
            if done { Tick().font(.title2) } else { Button(label, action: action).transition(.opacity) }
        }
        .animation(Tokens.spring, value: done)
    }
}

private struct ModelRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        SetupRow(symbol: "waveform", title: "Speech model", detail: detail) {
            if app.dictation.modelFailed {
                Button("Try Again", action: app.dictation.retryModel)
            } else if let progress = app.dictation.modelProgress {
                ProgressView(value: progress < 1 ? progress : nil).frame(width: 72)
            } else {
                Tick().font(.title2)
            }
        }
    }

    private var detail: String {
        if app.dictation.modelFailed { return "It failed to load. Check your connection." }
        if let progress = app.dictation.modelProgress { return progress < 1 ? "Downloading, \(Int(progress * 100))%" : "Getting ready" }
        return "Ready"
    }
}

// MARK: Microphone

private struct MicrophoneStep: View {
    @Environment(AppModel.self) private var app
    @State private var heard: TimeInterval = 0
    @State private var lastLevel = Date.now
    @State private var showHelp = false
    let next: () -> Void

    var body: some View {
        @Bindable var dictation = app.dictation
        StepPage(title: "Check your microphone", subtitle: "Say a few words. The bars should move with your voice.") {
            VStack(spacing: 22) {
                LiveWave(bar: app.bar)
                StatusMark(text: heard >= 1 ? "Glide can hear you" : "Listening", done: heard >= 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .card(padding: 0)
        } footer: {
            Picker("Microphone", selection: $dictation.microphoneID) {
                Text("System Default").tag("")
                ForEach(app.dictation.microphones) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().frame(maxWidth: 220)
            .onChange(of: app.dictation.microphoneID) {
                app.dictation.stopMicTest()
                app.dictation.startMicTest()
            }
            Spacer()
            Button("Not Moving?") { showHelp = true }
                .popover(isPresented: $showHelp, arrowEdge: .top) {
                    HelpNote(text: "Choose another microphone from the menu on the left. A Bluetooth headset may stay silent until it switches to its call microphone, so try the built-in one.") {}
                }
            Button("Continue", action: next).buttonStyle(GlideButton()).keyboardShortcut(.defaultAction)
        }
        .onAppear {
            app.dictation.refreshMicrophones()
            app.dictation.startMicTest()
        }
        .onDisappear { app.dictation.stopMicTest() }
        // About a second of speech moves on by itself.
        .onChange(of: app.bar.level) { _, level in
            let now = Date.now
            if level > 0.35 { heard += min(now.timeIntervalSince(lastLevel), 0.1) }
            lastLevel = now
        }
    }
}

/// The last few seconds of microphone level, newest on the right.
struct LiveWave: View {
    let bar: BarModel
    /// Off, the bars rest.
    let live: Bool
    let height: CGFloat
    @State private var history: [Float]

    init(bar: BarModel, live: Bool = true, count: Int = 56, height: CGFloat = 108) {
        (self.bar, self.live, self.height) = (bar, live, height)
        _history = State(initialValue: [Float](repeating: 0, count: count))
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(history.indices, id: \.self) { i in
                Capsule().fill(Tokens.tintGraphic.opacity(0.25 + 0.75 * Double(i) / Double(history.count - 1)))
                    .frame(minWidth: 2, maxWidth: 4).frame(height: 4 + (height - 4) * CGFloat(history[i]))
            }
        }
        .frame(height: height)
        .animation(.linear(duration: 0.05), value: history)
        .task(id: live) {
            guard live else { return history = history.map { _ in 0 } }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                history.removeFirst()
                history.append(bar.level)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(bar.level * 100)) percent")
    }
}

// MARK: Hotkey

private struct HotkeyStep: View {
    @Environment(AppModel.self) private var app
    @State private var showHelp = false
    @State private var heard = false
    let next: () -> Void

    private var lit: Bool {
        if case .recording = app.bar.state { return true }
        return false
    }

    var body: some View {
        StepPage(subtitle: "Hold it now and say anything. Double-tap to keep recording.") {
            Text("Hold")
            Keycap(app.dictation.shortcuts.dictate.label, size: 23)
            Text("to dictate")
        } stage: {
            VStack(spacing: 16) {
                DictateKey(shortcut: app.dictation.shortcuts.dictate, lit: lit)
                StatusMark(text: heard ? "Glide heard your key" : lit ? "Listening" : "Waiting for \(app.dictation.shortcuts.dictate.label)", done: heard)
            }
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                BarPreview(model: app.bar)
            }
            .card(padding: 0)
        } footer: {
            Button("Nothing Happens?") { showHelp = true }
                .popover(isPresented: $showHelp, arrowEdge: .top) {
                    HelpNote(text: app.dictation.shortcuts.dictate != .fn ? "Another app may be using \(app.dictation.shortcuts.dictate.label). You can pick another shortcut in Settings." : "macOS may be using fn itself. In Keyboard settings, set “Press fn key to” to “Do Nothing”, then try again.") {
                        if app.dictation.shortcuts.dictate == .fn {
                            Button("Open Keyboard Settings") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                            }
                        }
                    }
                }
            Spacer()
            Button("Continue", action: next).buttonStyle(GlideButton()).keyboardShortcut(.defaultAction)
        }
        .onAppear { app.dictation.listenOnly = true }
        .onDisappear { app.dictation.listenOnly = false }
        // A full hold and release ends in the bar's tick.
        .onChange(of: app.bar.state) { _, state in if state == .completed { heard = true } }
    }
}

/// The dictation key as it looks on a Mac keyboard. It sinks and lights while held.
private struct DictateKey: View {
    let shortcut: Shortcut
    let lit: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            Text(shortcut.label).font(.system(size: 19, weight: .medium, design: .rounded))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: shortcut == .fn ? .topTrailing : .center)
            if shortcut == .fn {
                Image(systemName: "globe").font(.system(size: 17, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .padding(12)
        .frame(minWidth: 88).frame(height: 88).fixedSize()
        // Dark ink on the lit key: white fails contrast on the Dark Mode tint.
        .foregroundStyle(lit ? AnyShapeStyle(Color(red: 0.16, green: 0.07, blue: 0.02)) : AnyShapeStyle(.primary))
        // Opaque fills: the cap covers its side as it sinks.
        .background(shape.fill(lit ? Tokens.tintGraphic : Tokens.cardFill.mix(with: .primary, by: 0.16)))
        .overlay(shape.strokeBorder(.primary.opacity(lit ? 0 : 0.1)))
        .offset(y: lit ? 4 : 0)
        .background(shape.fill(Tokens.cardFill.mix(with: .black, by: 0.3)).offset(y: 5))
        .animation(Tokens.spring, value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shortcut.label) key" + (lit ? ", held" : ""))
    }
}

private struct MeetingStep: View {
    let next: () -> Void

    var body: some View {
        StepPage(title: "Meetings on your terms", subtitle: "Glide always waits for you to start recording.") {
            HStack(spacing: 35) {
                MeetingPreview().frame(width: 228)
                MeetingPreferences()
            }
            .padding(24).frame(maxHeight: .infinity)
            .background(Tokens.well).clipShape(RoundedRectangle(cornerRadius: 20))
        } footer: {
            Spacer()
            Button("Continue", action: next).buttonStyle(GlideButton()).keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: Ghenti

/// Optional: a Ghenti account for sync, and the two opt-in reports. Everything here is off until switched on.
private struct GhentiStep: View {
    let next: () -> Void
    @Environment(AppModel.self) private var app
    @State private var crashReports = Telemetry.crashReports
    @State private var usageStatistics = Telemetry.usageStatistics

    var body: some View {
        StepPage(title: "Sync with Ghenti", subtitle: "Sign in to share transcripts and sync dictation. You can skip this step.") {
            HStack(alignment: .top, spacing: 28) {
                GhentiSignIn(width: 330)
                VStack(alignment: .leading, spacing: 14) {
                    SetupSwitch(title: "Sync across my devices", detail: "Encrypted with your vault key",
                                isOn: Binding(get: { app.account.syncEnabled }, set: { on in Task { await app.account.setSync(on) } }))
                        .disabled(app.account.user == nil || app.account.activity != nil)
                    Divider()
                    if Telemetry.canSendCrashReports {
                        SetupSwitch(title: "Send crash reports", detail: "Never what you dictate", isOn: $crashReports)
                            .onChange(of: crashReports) { _, on in Telemetry.crashReports = on }
                    }
                    SetupSwitch(title: "Send usage statistics", detail: "No account or device ID", isOn: $usageStatistics)
                        .onChange(of: usageStatistics) { _, on in Telemetry.usageStatistics = on }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            Spacer()
            Button(app.account.user == nil ? "Skip" : "Continue", action: next)
                .buttonStyle(GlideButton()).keyboardShortcut(.defaultAction)
        }
    }
}

/// A label on the left and its switch on the right edge, so a column of them lines up.
private struct SetupSwitch: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

// MARK: First dictation

private struct TryStep: View {
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var dictated = 0
    let done: () -> Void

    /// Text arrived from a dictation, not from typing.
    private var worked: Bool { dictated > 0 && !text.isEmpty }

    var body: some View {
        StepPage(title: "Say something", subtitle: "Click in the box, hold \(app.dictation.shortcuts.dictate.label) and speak.") {
            TextField("Your words appear here", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 17)).lineSpacing(3)
                .focused($focused)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(22)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .card(padding: 0)
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.cardRadius).strokeBorder(Tokens.tint.opacity(focused ? 0.8 : 0), lineWidth: 1.5)
            }
            .animation(Tokens.spring, value: focused)
        } footer: {
            // The model's state takes this slot until it is ready: nothing can be dictated before then.
            if app.dictation.modelFailed {
                Text("The speech model failed to load.").font(.callout).foregroundStyle(.secondary)
                Button("Try Again", action: app.dictation.retryModel)
            } else if let progress = app.dictation.modelProgress {
                ProgressView(value: progress < 1 ? progress : nil).frame(width: 96)
                Text("The speech model is still getting ready.").font(.callout).foregroundStyle(.secondary)
            } else if worked {
                StatusMark(text: "That worked", done: true).transition(.opacity)
            }
            Spacer()
            Button("Clear") {
                text = ""
                focused = true
            }
            .disabled(text.isEmpty)
            Button("Start Using Glide", action: done).buttonStyle(GlideButton())
        }
        .animation(Tokens.spring, value: worked)
        .onAppear {
            focused = true
            dictated = 0
        }
        .onChange(of: app.bar.state) { _, state in if state == .completed { dictated += 1 } }
    }
}
