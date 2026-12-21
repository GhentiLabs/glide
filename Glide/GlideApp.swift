import AudioCapture
import GlideCore
import SwiftUI

@main
struct GlideApp: App {
    @State private var app = AppModel()
    @State private var updates = Updates()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenu().environment(app).environment(updates)
        } label: {
            MenuBarLabel(app: app, delegate: delegate)
        }

        Window("Glide", id: "main") {
            MainWindow().environment(app).environment(updates)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 1040, height: 730)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Export Crash Reports…") { CrashReports.export() }
            }
        }

        Window("Welcome to Glide", id: "setup") {
            SetupWindow().environment(app)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("Ghenti", id: "ghenti") {
            GhentiWindow().environment(app)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("Settings", id: "settings") {
            SettingsView().environment(app)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

/// The menu bar glyph. SwiftUI renders it at launch, so it also hands the model a way to open windows.
private struct MenuBarLabel: View {
    let app: AppModel
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if app.meeting != nil {
                Image(systemName: app.meetingPaused ? "pause.circle.fill" : "mic.circle.fill")
                    .accessibilityLabel(app.meetingPaused ? "Meeting paused" : "Recording meeting")
            } else {
                Image(nsImage: Self.glyph)
            }
        }
        .onAppear {
            guard delegate.app == nil else { return }
            app.openWindow = { openWindow(id: $0) }
            delegate.app = app
            // `open Glide.app --args -show main` (or setup, settings) starts with that window up.
            if !app.isSetupDone {
                app.open("setup")
            } else if let window = UserDefaults.standard.string(forKey: "show") {
                app.open(window)
            } else if !delegate.launchedAtLogin {
                app.open("main")
            }
        }
    }

    @MainActor private static let glyph: NSImage = {
        let renderer = ImageRenderer(content: CaretMark().foregroundStyle(.black).frame(width: 16, height: 16))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        image.accessibilityDescription = "Glide"
        return image
    }()
}

/// Opening Glide shows its window, except when macOS starts it at login; opening it again while it runs does too.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppModel?
    private(set) var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        sender.setActivationPolicy(.accessory)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        app?.open(app?.isSetupDone == false ? "setup" : "main")
        return false
    }
}

private struct MenuBarMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(Updates.self) private var updates

    var body: some View {
        @Bindable var app = app
        Text(app.status)
        Divider()
        Picker("Microphone", selection: $app.microphoneID) {
            Text("System Default").tag("")
            ForEach(app.microphones) { Text($0.name).tag($0.id) }
        }
        Toggle("Pause Glide", isOn: $app.paused)
        if let meeting = app.meeting {
            Button(app.meetingPaused ? "Resume Meeting" : "Pause Meeting") { app.toggleMeetingPause() }
            Button(meeting.meeting.title == nil ? "Stop Recording the \(meeting.meeting.app) Call" : "Stop Recording the Meeting") { app.stopMeeting() }
        } else {
            Button("Record a Call") { app.startMeeting(nil) }
            Button("Record in Person") { app.startMeeting(nil, room: true) }
        }
        Divider()
        if !app.isSetupDone { Button("Set Up Glide…") { app.open("setup") } }
        Button("Open Glide") { app.open("main") }
        Button("Settings…") { app.open("settings") }.keyboardShortcut(",")
        if let version = updates.ready {
            Button("Restart to Update to \(version)") { updates.installNow() }
        } else {
            Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck)
        }
        Divider()
        Button("Quit Glide") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
