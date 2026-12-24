import AppKit
import GlideCore
import SwiftUI

/// The floating bar, the popup panel beside it, and the snap target shown while dragging.
@MainActor
public final class BarPanel {
    /// Room for the largest bar and its shadow; the rest of the panel is transparent and clicks pass through it.
    private static let long: CGFloat = 240
    private static let short: CGFloat = 52
    /// Fixed, with room for a long message; clicks pass through the transparent part.
    private static let popupSize = NSSize(width: 304, height: 240)

    private let panel: NSPanel
    private let popup: NSPanel
    private let preview: NSPanel
    private let model: BarModel
    /// Looked up when the bar is placed, not on every mouse move of a drag.
    private var dockShowing = true
    private var screen: NSScreen? { panel.screen ?? NSScreen.screens.first }

    public init(model: BarModel) {
        self.model = model
        panel = Self.makePanel(size: NSSize(width: Self.long, height: Self.short))
        popup = Self.makePanel(size: Self.popupSize)
        preview = Self.makePanel(size: NSSize(width: Self.long, height: Self.short))
        preview.ignoresMouseEvents = true
        panel.contentView = Self.host(
            BarView(model: model, onDrag: { [weak self] in self?.drag() }, onDrop: { [weak self] in self?.drop() }))
        popup.contentView = Self.host(PopupView(model: model))
        preview.contentView = Self.host(SnapPreview(model: model))
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.place(animated: false) } }
        // A full-screen Space has no Dock, so the bar drops to the bezel there and climbs back on the way out.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.followDock() } }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.dock.prefchanged"), object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.followDock() } }
        model.onStart = { [weak self] in self?.rejoinSpace() }
    }

    /// The Dock takes a moment to come or go, so look now and again once it has settled.
    private func followDock() {
        place(animated: true)
        rejoinSpace()
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            if !model.dragging { place(animated: true) }
            rejoinSpace()
        }
    }

    /// macOS can drop a panel from a full-screen Space and leave it on the desktop, where it still counts as visible.
    /// Ordering it front puts it back. Checks all of Glide's floating panels, so a meeting's controls come back too.
    private func rejoinSpace() {
        for case let panel as NSPanel in NSApp.windows
        where panel.isVisible && !panel.isOnActiveSpace && panel.collectionBehavior.contains(.canJoinAllSpaces) {
            panel.orderFrontRegardless()
        }
    }

    /// A hosting view that leaves the panel's size to us; by default it resizes the window to fit its content.
    static func host(_ view: some View) -> NSView {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        return host
    }

    private static func makePanel(size: NSSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar  // above the menu bar, so the bar can sit on the top bezel
        // Not `.stationary`: that ties the panel to the desktop, which macOS shrinks to 90% behind a full-screen Space,
        // leaving the bar small, off the bezel and with its buttons out of line with the clicks meant for them.
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        return panel
    }

    public func show() {
        place(animated: false)
        panel.orderFrontRegardless()
        popup.orderFrontRegardless()
        preview.orderFrontRegardless()
    }

    /// A full-screen Space hides the Dock, yet `visibleFrame` keeps the Dock's inset there. The window list knows.
    /// shortcut: one answer for every display; check the Dock window's own display if two-screen setups misplace the bar.
    private static var dockIsShowing: Bool {
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains {
            $0[kCGWindowOwnerPID as String] as? Int32 == dock
                && $0[kCGWindowLayer as String] as? Int32 == CGWindowLevelForKey(.dockWindow)
        }
    }

    /// The screen without the Dock, so the bar sits on top of it rather than over its icons.
    /// The menu bar stays in: the bar may hang from the top bezel.
    private func area(of screen: NSScreen) -> NSRect {
        guard dockShowing else { return screen.frame }
        var area = screen.visibleFrame
        area.size.height = screen.frame.maxY - area.minY
        return area
    }

    private func frame(for anchor: BarAnchor, on screen: NSScreen) -> NSRect {
        let size = anchor.isVertical ? NSSize(width: Self.short, height: Self.long) : NSSize(width: Self.long, height: Self.short)
        let edge = anchor.point(in: area(of: screen))
        var origin = NSPoint(
            x: anchor.edges.contains(.leading) ? edge.x : anchor.edges.contains(.trailing) ? edge.x - size.width : edge.x - size.width / 2,
            y: anchor.edges.contains(.bottom) ? edge.y : anchor.edges.contains(.top) ? edge.y - size.height : edge.y - size.height / 2)
        // Top centre hangs below the camera housing on notched displays.
        if anchor == .top { origin.y -= screen.safeAreaInsets.top }
        return NSRect(origin: origin, size: size)
    }

    /// The popup sits on the screen side of the bar, centred on `aimX` (the idle bar's centre) where the screen allows.
    private func popupFrame(beside bar: NSRect, anchor: BarAnchor, aimX: CGFloat, on screen: NSScreen) -> NSRect {
        let size = Self.popupSize
        // Leaves the card just clear of the hovered bar (24 pt), so a tip's pointer ends near the idle one.
        let gap: CGFloat = 16
        var origin: NSPoint
        switch anchor {
        case .left: origin = NSPoint(x: bar.minX + gap, y: bar.midY - size.height / 2)
        case .right: origin = NSPoint(x: bar.maxX - gap - size.width, y: bar.midY - size.height / 2)
        case .top, .topLeft, .topRight: origin = NSPoint(x: aimX - size.width / 2, y: bar.maxY - gap - size.height)
        default: origin = NSPoint(x: aimX - size.width / 2, y: bar.minY + gap)
        }
        let visible = area(of: screen)
        origin.x = min(max(origin.x, visible.minX - 4), visible.maxX - size.width + 4)
        return NSRect(origin: origin, size: size)
    }

    private func place(animated: Bool) {
        guard let screen else { return }
        dockShowing = Self.dockIsShowing
        let anchor = model.anchor
        let target = frame(for: anchor, on: screen)
        let half = anchor.idleSize.length / 2
        let aimX = anchor.edges.contains(.leading) ? target.minX + half : anchor.edges.contains(.trailing) ? target.maxX - half : target.midX
        let popupFrame = popupFrame(beside: target, anchor: anchor, aimX: aimX, on: screen)
        popup.setFrame(popupFrame, display: true)
        model.pointerShift = anchor.isVertical ? 0 : aimX - popupFrame.midX
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
    }

    private func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? screen
    }

    private func drag() {
        model.dragging = true
        let mouse = NSEvent.mouseLocation
        panel.setFrame(
            NSRect(x: mouse.x - Self.long / 2, y: mouse.y - Self.short / 2, width: Self.long, height: Self.short),
            display: true)
        guard let target = screen(at: mouse) else { return }
        let next = BarAnchor.nearest(to: mouse, in: area(of: target))
        if next != model.preview {
            preview.setFrame(frame(for: next, on: target), display: true)
            model.preview = next
        }
    }

    private func drop() {
        let mouse = NSEvent.mouseLocation
        if let target = screen(at: mouse) { model.anchor = .nearest(to: mouse, in: area(of: target)) }
        UserDefaults.standard.set(model.anchor.rawValue, forKey: "barAnchor")
        model.dragging = false
        model.preview = nil
        place(animated: true)
    }
}
