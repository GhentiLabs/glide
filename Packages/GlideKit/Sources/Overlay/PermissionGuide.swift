import AppKit
import GlideCore
import SwiftUI

/// Opens the right System Settings pane and floats a bar under its list showing what to do there.
@MainActor
public final class PermissionGuide {
    public enum Permission: Sendable {
        case accessibility, microphone

        var url: URL {
            switch self {
            case .accessibility: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            case .microphone: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
            }
        }

        /// macOS takes an app dropped into the Accessibility list, but not into the Microphone one.
        var takesDrop: Bool { self == .accessibility }

        var size: NSSize { NSSize(width: 440, height: takesDrop ? 138 : 60) }
    }

    public enum Outcome: Sendable { case granted, settingsClosed, timedOut }

    private var panel: NSPanel?

    public init() {}

    /// Returns once the permission is granted, Settings is closed, or two minutes pass.
    public func guide(_ permission: Permission, isGranted: @escaping () -> Bool) async -> Outcome {
        NSWorkspace.shared.open(permission.url)
        let panel = makePanel(permission)
        self.panel = panel
        defer {
            panel.orderOut(nil)
            self.panel = nil
        }
        var sawSettings = false
        for _ in 0..<240 {
            if isGranted() { return .granted }
            if let frame = Self.settingsWindowFrame() {
                sawSettings = true
                let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
                panel.setFrameOrigin(Self.origin(under: frame, size: permission.size, in: screen?.visibleFrame ?? frame))
                panel.orderFrontRegardless()
            } else if sawSettings {
                return .settingsClosed
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return .timedOut
    }

    private func makePanel(_ permission: Permission) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: permission.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .modalPanel  // above System Settings
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = BarPanel.host(GuideBar(permission: permission))
        return panel
    }

    /// The Settings window's frame in AppKit coordinates. Window bounds need no permission to read.
    private static func settingsWindowFrame() -> NSRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let info = windows.first(where: {
            $0[kCGWindowOwnerName as String] as? String == "System Settings" && $0[kCGWindowLayer as String] as? Int == 0
        }),
            let bounds = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds),
            let primary = NSScreen.screens.first
        else { return nil }
        return NSRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Under the window, below its list rather than its sidebar. A window that reaches the bottom of the screen is overlapped.
    static func origin(under window: NSRect, size: NSSize, in bounds: NSRect) -> NSPoint {
        NSPoint(x: min(max(window.maxX - size.width - 20, bounds.minX), bounds.maxX - size.width),
                y: max(window.minY - size.height - 10, bounds.minY + 10))
    }
}

private struct GuideBar: View {
    let permission: PermissionGuide.Permission
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white, Tokens.tintGraphic)
                    .symbolEffect(.bounce.up, options: .repeat(.periodic(delay: 1.5)), isActive: !reduceMotion)
                    .accessibilityHidden(true)
                switch permission {
                case .accessibility: Text("Drag **Glide** into the list above to turn on **Accessibility**")
                case .microphone: Text("Switch on **Glide** in the list above to allow the **Microphone**")
                }
            }
            .font(.system(size: 13))
            if permission.takesDrop {
                HStack(spacing: 12) {
                    Image(nsImage: AppDragSource.icon).resizable().frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Glide").font(.system(size: 14, weight: .semibold))
                        Text("Already in the list? Use its switch.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                    }
                    Spacer()
                    Image(systemName: "hand.draw").font(.system(size: 18)).foregroundStyle(.white.opacity(0.65))
                }
                .padding(.horizontal, 14).frame(maxHeight: .infinity)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
                .overlay(AppDragSource())
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Tokens.popupRadius).fill(Tokens.barGlass))
    }
}

/// Drags the app itself, as Finder would. AppKit, so the drag starts on the first click and carries a plain file URL.
private struct AppDragSource: NSViewRepresentable {
    static var icon: NSImage { NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }

    func makeNSView(context: Context) -> NSView { Source() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Source: NSView, NSDraggingSource {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}  // claims the click, so the drag comes here
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDragged(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            let point = convert(event.locationInWindow, from: nil)
            item.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48), contents: AppDragSource.icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .link, .generic]  // never a move
        }
    }
}
