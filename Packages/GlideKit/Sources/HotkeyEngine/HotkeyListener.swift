import CoreGraphics
import Foundation

/// Listens for Glide's shortcuts through an active HID-level event tap on its own thread.
public final class HotkeyListener: @unchecked Sendable {
    public enum ListenerError: Error { case notTrusted }

    /// What is pressed while the user picks a shortcut.
    public enum Press: Sendable, Equatable {
        case holding(CGEventFlags)
        case shortcut(Shortcut)
    }

    /// What macOS adds after a lone fn tap; the app in front opens the emoji picker on it.
    private static let globeKeyCode: Int64 = 179
    private static let returnKeyCodes: Set<Int64> = [36, 76]  // Return and keypad Enter

    private let onStart: @Sendable () -> Void
    private let onAction: @Sendable (HotkeyGesture.Action) -> Void
    private let onPasteLast: @Sendable () -> Void
    private let lock = NSLock()
    // Guarded by `lock`: the tap thread and the main thread both touch them.
    private var shortcuts: Shortcuts
    private var gesture = HotkeyGesture()
    private var dictateDown = false
    private var paused = false
    private var onPress: (@Sendable (Press) -> Void)?
    /// The modifier pressed by itself while picking a shortcut. Letting go of it picks it.
    private var loneModifier: Int64?
    private var pickedAt = -TimeInterval.infinity
    private var tap: CFMachPort?
    private var returns = 0

    /// Return presses seen so far, from any app. The edit tracker watches it to tell a sent message from a new line.
    public var returnCount: Int { lock.withLock { returns } }

    /// `onStart` runs at once on the tap's own thread, before `.start` reaches `onAction`, and must not block: every key waits for it.
    /// The other callbacks run on the main queue.
    public init(shortcuts: Shortcuts = .init(), onStart: @escaping @Sendable () -> Void = {}, onAction: @escaping @Sendable (HotkeyGesture.Action) -> Void, onPasteLast: @escaping @Sendable () -> Void) {
        self.shortcuts = shortcuts
        self.onStart = onStart
        self.onAction = onAction
        self.onPasteLast = onPasteLast
    }

    public func setShortcuts(_ value: Shortcuts) {
        lock.withLock {
            shortcuts = value
            gesture = HotkeyGesture()
            dictateDown = false
        }
    }

    /// While set, every key goes here, on the main queue, and nowhere else.
    public func pick(_ onPress: (@Sendable (Press) -> Void)?) {
        lock.withLock {
            self.onPress = onPress
            loneModifier = nil
            gesture = HotkeyGesture()
            dictateDown = false
            if onPress == nil { pickedAt = ProcessInfo.processInfo.systemUptime }
        }
    }

    /// While paused every key passes through untouched.
    public func setPaused(_ value: Bool) {
        lock.withLock {
            paused = value
            gesture = HotkeyGesture()
            dictateDown = false
        }
    }

    /// Forget the current gesture, after a recording ended some other way (the bar's stop button).
    public func reset() { lock.withLock { gesture = HotkeyGesture() } }

    /// Needs Accessibility trust; throws `notTrusted` without it.
    public func start() throws {
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue) | CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, info in
                    let listener = Unmanaged<HotkeyListener>.fromOpaque(info!).takeUnretainedValue()
                    return listener.handle(type: type, event: event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { throw ListenerError.notTrusted }
        self.tap = tap
        let thread = Thread { [self] in
            guard let tap = self.tap else { return }
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "Glide hotkey tap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        // Glide's own ⌘V isn't the user pressing a key.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return Unmanaged.passUnretained(event) }
        // Not event.timestamp: on Apple silicon it counts mach ticks, not nanoseconds, which made every hold look like a tap.
        let t = ProcessInfo.processInfo.systemUptime
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        var actions: [HotkeyGesture.Action] = []
        var pasteLast = false
        let swallow: Bool = lock.withLock {
            if onPress != nil { return pick(type, keyCode, event.flags, repeated: repeated) }
            if type == .keyDown, Self.returnKeyCodes.contains(keyCode) { returns += 1 }
            guard !paused else { return false }
            let dictate = shortcuts.dictate
            let isFn = dictate == .fn
            switch type {
            case .flagsChanged where dictate.isModifier && keyCode == dictate.keyCode:
                let down = Shortcut.isDown(keyCode, in: event.flags)
                guard down != dictateDown else { return isFn }
                dictateDown = down
                // ⌥ after ⌘ is the start of another shortcut.
                if down, !isFn, !Shortcut.isAlone(keyCode, in: event.flags) { return false }
                if let action = down ? gesture.keyDown(at: t) : gesture.keyUp(at: t) { actions = [action] }
                return isFn  // keeps macOS from opening the emoji picker or its own dictation; other modifiers still work as themselves
            case .keyDown where keyCode == Self.globeKeyCode, .keyUp where keyCode == Self.globeKeyCode:
                return isFn || t - pickedAt < 1
            case .keyDown:
                let held = Shortcut.held(event.flags, with: keyCode)
                let pressed = Shortcut(keyCode, held)
                if pressed == dictate || (dictateDown && keyCode == dictate.keyCode) {
                    guard !repeated else { return true }
                    dictateDown = true
                    if let action = gesture.keyDown(at: t) { actions = [action] }
                    return true
                }
                if pressed == shortcuts.handsFree {
                    if !repeated { actions = gesture.toggleHandsFree(at: t) }
                    return true
                }
                // The dictation key may still be down, so other modifiers don't matter.
                if keyCode == shortcuts.cancel.keyCode, held.isSuperset(of: shortcuts.cancel.flags), let action = gesture.escape() {
                    actions = [action]
                    return true
                }
                pasteLast = pressed == shortcuts.pasteLast && !repeated
                if pressed == shortcuts.pasteLast || (dictate.isModifier && !isFn), let action = gesture.interrupt() { actions = [action] }
                return pressed == shortcuts.pasteLast
            case .keyUp where dictateDown && !dictate.isModifier && keyCode == dictate.keyCode:
                dictateDown = false
                if let action = gesture.keyUp(at: t) { actions = [action] }
                return true
            default:
                return false
            }
        }
        if actions.contains(.start) { onStart() }
        if !actions.isEmpty {
            DispatchQueue.main.async { [onAction, actions] in actions.forEach(onAction) }
        }
        if pasteLast { DispatchQueue.main.async(execute: onPasteLast) }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// One key event while the user picks a shortcut. Call with `lock` held.
    private func pick(_ type: CGEventType, _ keyCode: Int64, _ flags: CGEventFlags, repeated: Bool) -> Bool {
        var press: Press?
        switch type {
        case .flagsChanged:
            guard Shortcut.isModifier(keyCode) else { return false }  // Caps Lock
            if Shortcut.isDown(keyCode, in: flags) {
                loneModifier = Shortcut.isAlone(keyCode, in: flags) ? keyCode : nil
                press = .holding(Shortcut.held(flags))
            } else {
                press = loneModifier == keyCode ? .shortcut(Shortcut(keyCode, [])) : .holding(Shortcut.held(flags))
                loneModifier = nil
            }
        case .keyDown where keyCode != Self.globeKeyCode && !repeated:
            loneModifier = nil
            press = .shortcut(Shortcut(keyCode, Shortcut.held(flags, with: keyCode)))
        default:
            break
        }
        if let press { DispatchQueue.main.async { [onPress] in onPress?(press) } }
        return true
    }
}
