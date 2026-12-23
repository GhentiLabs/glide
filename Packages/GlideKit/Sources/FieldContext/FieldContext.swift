import AppKit
import ApplicationServices
import GlideCore
import os

/// What was in the focused text field when recording started.
public struct FieldSnapshot: Sendable {
    public var bundleID: String?
    public var role: String?
    public var isSecure: Bool
    /// Nil when the field's text could not be read.
    public var before: String?
    public var selected: String?
    public var after: String?

    public var value: String? { before.map { $0 + (selected ?? "") + (after ?? "") } }
}

/// A text field held after a paste, so the edit tracker keeps reading the same one even if focus moves within the app.
public final class TrackedField: @unchecked Sendable {
    let element: AXUIElement
    public let pid: pid_t
    public let kind: FieldKind

    init(element: AXUIElement, pid: pid_t, kind: FieldKind) {
        self.element = element
        self.pid = pid
        self.kind = kind
    }
}

public enum FieldRead: Sendable {
    /// The text, and the cursor as a character offset into it when known.
    case text(String, cursor: Int?)
    case failed
    /// The element died: its window closed or the app quit.
    case gone
}

/// Reads and writes the focused text field through Accessibility.
/// shortcut: the snapshot before recording reads native fields only; web fields get their text from markers after the paste, without a cursor.
public enum FieldContext {
    /// Stops a hung app from freezing dictation.
    private static let timeout: Float = 0.5
    /// How long a Chromium or Electron app gets to build its accessibility tree once asked.
    private static let treeWait: Duration = .milliseconds(800)
    private static let log = Logger(subsystem: "com.ghentilabs.glide", category: "field")

    /// Nil when nothing has keyboard focus. Blocks for up to about a second; call off the main thread.
    public static func snapshot() -> FieldSnapshot? {
        guard let element = focusedElement() else { return nil }
        let role: String? = attribute(element, kAXRoleAttribute)
        let subrole: String? = attribute(element, kAXSubroleAttribute)
        var snapshot = FieldSnapshot(
            bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, role: role,
            isSecure: role == "AXSecureTextField" || subrole == "AXSecureTextField")
        // Never read a password field.
        guard !snapshot.isSecure, let value: String = attribute(element, kAXValueAttribute),
            let rangeValue: AXValue = attribute(element, kAXSelectedTextRangeAttribute)
        else { return snapshot }
        var range = CFRange()
        guard AXValueGetValue(rangeValue, .cfRange, &range) else { return snapshot }
        // Accessibility counts UTF-16 units.
        let utf16 = value.utf16
        guard range.location >= 0, range.length >= 0, range.location + range.length <= utf16.count else { return snapshot }
        let start = utf16.index(utf16.startIndex, offsetBy: range.location)
        let end = utf16.index(start, offsetBy: range.length)
        snapshot.before = String(value[..<start])
        snapshot.selected = String(value[start..<end])
        snapshot.after = String(value[end...])
        return snapshot
    }

    /// The focused field, held for tracking. Nil for password fields and when nothing has focus.
    public static func trackedField() -> TrackedField? {
        guard let element = focusedElement(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let role: String? = attribute(element, kAXRoleAttribute)
        let subrole: String? = attribute(element, kAXSubroleAttribute)
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else { return nil }
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let web = (attribute(element, kAXValueAttribute) as String?) == nil
        return TrackedField(element: element, pid: pid, kind: terminals.contains(bundle) ? .terminal : web ? .web : .native)
    }

    /// One read of a held field. Blocks for up to `timeout`; call off the main thread.
    /// Very long fields (terminal scrollback, big documents) are read as a window around the cursor.
    public static func read(_ field: TrackedField) -> FieldRead {
        let element = field.element
        var count: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count)
        if status == .invalidUIElement { return .gone }
        if let count = count as? Int, count > windowThreshold {
            let caret = selection(element)?.location ?? count
            let start = max(0, caret - window / 2), length = min(count, caret + window / 2) - start
            var range = CFRange(location: start, length: length)
            guard let value = AXValueCreate(.cfRange, &range), let text: String = parameterized(element, kAXStringForRangeParameterizedAttribute, value)
            else { return .failed }
            return .text(text, cursor: characters(in: text, utf16: caret - start))
        }
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) {
        case .success:
            if let text = value as? String { return .text(text, cursor: selection(element).flatMap { characters(in: text, utf16: $0.location) }) }
        case .invalidUIElement: return .gone
        default: break
        }
        // Web content that exposes no string value: read it through text markers.
        guard let range: AnyObject = parameterized(element, "AXTextMarkerRangeForUIElement", element),
            let text: String = parameterized(element, "AXStringForTextMarkerRange", range)
        else { return .failed }
        return .text(text, cursor: nil)
    }

    static let windowThreshold = 50_000
    static let window = 8_000
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm",
    ]

    private static func selection(_ element: AXUIElement) -> CFRange? {
        guard let value: AXValue = attribute(element, kAXSelectedTextRangeAttribute) else { return nil }
        var range = CFRange()
        return AXValueGetValue(value, .cfRange, &range) ? range : nil
    }

    /// Accessibility counts UTF-16 units; the tracker counts characters.
    private static func characters(in text: String, utf16 offset: Int) -> Int? {
        guard offset >= 0, offset <= text.utf16.count else { return nil }
        return String(text.utf16.prefix(offset))?.count
    }

    private static func parameterized<T>(_ element: AXUIElement, _ name: String, _ parameter: AnyObject) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success else { return nil }
        return value as? T
    }

    /// The focused field's whole text, if readable.
    public static func currentValue() -> String? {
        focusedElement().flatMap { attribute($0, kAXValueAttribute) }
    }

    /// Writes `text` over the selection in the focused field. The fallback when a paste does not land.
    public static func insert(_ text: String) -> Bool {
        guard let element = focusedElement() else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    private static func focusedElement() -> AXUIElement? {
        let deadline = ContinuousClock.now + treeWait
        var error = AXError.success
        while true {
            if let element = queryFocused(&error) { return element }
            // A tree that's still building can answer with any error, so wait out the deadline before giving up.
            guard ContinuousClock.now < deadline else { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        log.notice("no focused element: AXError \(error.rawValue, privacy: .public)")
        if let app = NSWorkspace.shared.frontmostApplication, isChromium(app) { requestWebAccessibility(app.processIdentifier) }
        return nil
    }

    /// Chromium browsers (Chrome, Brave, Edge) ignore AXManualAccessibility and expose a page's fields only once an assistive
    /// app sets AXEnhancedUserInterface, about two seconds later. It stays on until the browser quits.
    private static func requestWebAccessibility(_ pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Chromium names its framework after the product: "Brave Browser Framework", "Google Chrome Framework".
    private static func isChromium(_ app: NSRunningApplication) -> Bool {
        guard let frameworks = app.bundleURL?.appendingPathComponent("Contents/Frameworks").path else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: frameworks))?.contains { $0.hasSuffix(" Framework.framework") } ?? false
    }

    private static func queryFocused(_ error: inout AXError) -> AXUIElement? {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Chromium and Electron apps build their accessibility tree only when asked, and drop it again after a while
        // unused, so ask every time.
        if let pid { exposeAccessibility(pid) }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var value: CFTypeRef?
        error = AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value)
        if error != .success, let pid {
            // Some apps answer only through their own application element.
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, timeout)
            error = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
        }
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    private static func exposeAccessibility(_ pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// What the windows of a Zoom call say to a screen reader, nearest the top first, and whether that's all of it. Skips
    /// Zoom's main window, where chats are, and anything typed.
    public static func zoomLabels(pid: pid_t) -> (labels: [String], complete: Bool) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) else { return ([], false) }
        var queue = windows.filter { attribute($0, kAXTitleAttribute) != "Zoom Workplace" }
        let keys = [kAXRoleAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute, kAXChildrenAttribute] as CFArray
        let deadline = ContinuousClock.now + .milliseconds(400)
        var labels: [String] = [], index = 0
        while index < queue.count {
            guard index < 400, ContinuousClock.now < deadline else { return (labels, false) }
            AXUIElementSetMessagingTimeout(queue[index], timeout)
            var copied: CFArray?
            // One question for all five, since each takes Zoom a moment to answer. What an element lacks comes back as an error value.
            AXUIElementCopyMultipleAttributeValues(queue[index], keys, AXCopyMultipleAttributeOptions(), &copied)
            index += 1
            guard let values = copied as? [AnyObject], values.count == 5, let role = values[0] as? String,
                  ![kAXTextAreaRole, kAXTextFieldRole, "AXWebArea"].contains(role) else { continue }
            labels += values[1...3].compactMap { $0 as? String }.filter { !$0.isEmpty }
            // Zoom nests a button in itself twenty deep.
            if role != kAXButtonRole, let children = values[4] as? [AXUIElement] { queue += children }
        }
        return (labels, true)
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
