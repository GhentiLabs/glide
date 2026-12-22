import AppKit
import Testing
@testable import Overlay

@Suite(.serialized) struct BarPanelTests {
    /// macOS can drop the bar from a full-screen Space while leaving it "visible" on the desktop, so nothing looks wrong to the app.
    @Test(arguments: ["changing Space", "starting a dictation"])
    @MainActor func returnsToASpaceItWasDroppedFrom(by event: String) async throws {
        _ = NSApplication.shared
        let model = BarModel()
        let bar = BarPanel(model: model)
        bar.show()
        let panels = NSApp.windows.filter { $0 is NSPanel && $0.isVisible }
        defer { panels.forEach { $0.orderOut(nil) } }
        // macOS adds a panel to its Spaces a moment after it's shown, and only then can it be dropped.
        try await wait {
            try Spaces.drop(panels)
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
    @MainActor private func wait(at location: SourceLocation = #_sourceLocation, for condition: () throws -> Bool) async throws {
        for _ in 0..<60 where try !condition() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try condition(), sourceLocation: location)
    }
}

/// No public call takes a window out of a Space, so this goes to the window server the way macOS does.
private enum Spaces {
    @MainActor static func drop(_ windows: [NSWindow]) throws {
        let server = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        let connection = unsafeBitCast(try #require(dlsym(server, "CGSMainConnectionID")), to: (@convention(c) () -> Int32).self)()
        let active = unsafeBitCast(try #require(dlsym(server, "CGSGetActiveSpace")), to: (@convention(c) (Int32) -> Int).self)(connection)
        let remove = unsafeBitCast(
            try #require(dlsym(server, "CGSRemoveWindowsFromSpaces")), to: (@convention(c) (Int32, CFArray, CFArray) -> Void).self)
        remove(connection, windows.map(\.windowNumber) as CFArray, [active] as CFArray)
    }
}
