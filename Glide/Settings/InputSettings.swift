import AppKit
import AudioCapture
import CoreAudio
import GlideCore
import HotkeyEngine
import SwiftUI

/// Two cards of the same height, or one above the other where there's no room.
struct InputSettings: View {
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

private extension View {
    /// Runs when the page goes, or the user turns to another app.
    func onLeave(_ action: @escaping () -> Void) -> some View {
        onDisappear(perform: action)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in action() }
    }
}
