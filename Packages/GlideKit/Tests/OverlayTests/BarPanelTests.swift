import AppKit
import Testing
@testable import Overlay

@Suite(.serialized) struct BarPanelTests {
    /// macOS can drop the bar from a full-screen Space while leaving it "visible" on the desktop, so nothing looks wrong to the app.
    /// Needs a second Space, such as an app in full screen: macOS won't take a window out of its only one.
    @Test(.enabled(if: Spaces.count > 1), arguments: ["changing Space", "starting a dictation"])
    @MainActor func returnsToASpaceItWasDroppedFrom(by event: String) async throws {
        _ = NSApplication.shared
        let model = BarModel()
        let bar = BarPanel(model: model)
        bar.show()
        let panels = NSApp.windows.filter { $0 is NSPanel && $0.isVisible }
        defer { panels.forEach { $0.orderOut(nil) } }
        // macOS adds a panel to its Spaces a moment after it's shown, and only then can it be dropped.
        try await wait {
            Spaces.drop(panels)
            return !panels.contains(where: \.isOnActiveSpace)
        }
        #expect(panels.count == 3 && panels.allSatisfy(\.isVisible))

        if event == "changing Space" {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        } else {
            model.state = .recording(handsFree: false)
        }
        try await wait { panels.allSatisfy(\.isOnActiveSpace) }
    }

    /// The window server answers a moment later.
    @MainActor private func wait(at location: SourceLocation = #_sourceLocation, for condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(condition(), sourceLocation: location)
    }
}

/// No public call takes a window out of a Space or counts them, so this asks the window server the way macOS does.
private enum Spaces {
    private static func call<T>(_ name: String, as type: T.Type) -> T {
        unsafeBitCast(dlsym(dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW), name)!, to: type)
    }
    private static var connection: Int32 { call("CGSMainConnectionID", as: (@convention(c) () -> Int32).self)() }

    static var count: Int {
        let displays = call("CGSCopyManagedDisplaySpaces", as: (@convention(c) (Int32) -> Unmanaged<CFArray>).self)(connection).takeRetainedValue()
        return (displays as? [[String: Any]] ?? []).reduce(0) { $0 + (($1["Spaces"] as? [Any])?.count ?? 0) }
    }

    @MainActor static func drop(_ windows: [NSWindow]) {
        let active = call("CGSGetActiveSpace", as: (@convention(c) (Int32) -> Int).self)(connection)
        let remove = call("CGSRemoveWindowsFromSpaces", as: (@convention(c) (Int32, CFArray, CFArray) -> Void).self)
        remove(connection, windows.map(\.windowNumber) as CFArray, [active] as CFArray)
    }
}
