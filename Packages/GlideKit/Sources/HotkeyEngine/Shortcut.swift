import Carbon.HIToolbox
import CoreGraphics

/// A key with the modifiers held with it, or a modifier key alone, such as fn.
public struct Shortcut: Codable, Hashable, Sendable {
    public let keyCode: Int64
    let modifiers: UInt64

    init(_ keyCode: Int, _ modifiers: CGEventFlags = []) { self.init(Int64(keyCode), modifiers) }

    init(_ keyCode: Int64, _ modifiers: CGEventFlags) { (self.keyCode, self.modifiers) = (keyCode, modifiers.rawValue) }

    public static let fn = Shortcut(kVK_Function)
    public static let escape = Shortcut(kVK_Escape)

    private struct Modifier {
        let name: String
        let flag: CGEventFlags
        /// Set in an event's flags while this key is down, where `flag` is shared by the left and right ones (IOLLEvent.h).
        let bit: UInt64
    }

    private static let modifierKeys: [Int64: Modifier] = [
        Int64(kVK_Function): Modifier(name: "fn", flag: .maskSecondaryFn, bit: CGEventFlags.maskSecondaryFn.rawValue),
        Int64(kVK_Control): Modifier(name: "left ⌃", flag: .maskControl, bit: 0x1),
        Int64(kVK_RightControl): Modifier(name: "right ⌃", flag: .maskControl, bit: 0x2000),
        Int64(kVK_Option): Modifier(name: "left ⌥", flag: .maskAlternate, bit: 0x20),
        Int64(kVK_RightOption): Modifier(name: "right ⌥", flag: .maskAlternate, bit: 0x40),
        Int64(kVK_Shift): Modifier(name: "left ⇧", flag: .maskShift, bit: 0x2),
        Int64(kVK_RightShift): Modifier(name: "right ⇧", flag: .maskShift, bit: 0x4),
        Int64(kVK_Command): Modifier(name: "left ⌘", flag: .maskCommand, bit: 0x8),
        Int64(kVK_RightCommand): Modifier(name: "right ⌘", flag: .maskCommand, bit: 0x10),
    ]

    private static let symbols: [(CGEventFlags, String)] = [
        (.maskSecondaryFn, "fn"), (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘"),
    ]

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9",
        kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let navigationKeys: [Int: String] = [
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "home", kVK_End: "end",
        kVK_PageUp: "page up", kVK_PageDown: "page down", kVK_ForwardDelete: "⌦", kVK_Help: "help",
    ]

    private static let namedKeys: [Int: String] = [
        kVK_Escape: "esc", kVK_Space: "space", kVK_Tab: "tab", kVK_Return: "return", kVK_ANSI_KeypadEnter: "enter", kVK_Delete: "delete",
    ]

    /// The modifiers held with a key. macOS also marks arrows and F keys as fn whether or not it's down.
    static func held(_ flags: CGEventFlags, with keyCode: Int64 = -1) -> CGEventFlags {
        let held = flags.intersection(CGEventFlags(symbols.map(\.0)))
        let key = Int(keyCode)
        return functionKeys[key] == nil && navigationKeys[key] == nil ? held : held.subtracting(.maskSecondaryFn)
    }

    static func isModifier(_ keyCode: Int64) -> Bool { modifierKeys[keyCode] != nil }

    /// Just a modifier key, which types nothing by itself.
    public var isModifier: Bool { Self.isModifier(keyCode) }
    var isFunctionKey: Bool { Self.functionKeys[Int(keyCode)] != nil }
    var flags: CGEventFlags { CGEventFlags(rawValue: modifiers) }

    static func isDown(_ keyCode: Int64, in flags: CGEventFlags) -> Bool { flags.rawValue & (modifierKeys[keyCode]?.bit ?? 0) != 0 }

    /// No other modifier is down with this one.
    static func isAlone(_ keyCode: Int64, in flags: CGEventFlags) -> Bool { held(flags) == modifierKeys[keyCode]?.flag }

    /// One name for each key to draw.
    @MainActor public var keys: [String] {
        if let modifier = Self.modifierKeys[keyCode] { return [modifier.name] }
        let key = Int(keyCode)
        return Self.keys(for: flags) + [Self.functionKeys[key] ?? Self.navigationKeys[key] ?? Self.namedKeys[key] ?? Self.typed(by: keyCode)]
    }

    /// For a sentence or a single key cap.
    @MainActor public var label: String {
        let keys = keys
        // Symbols run together, as in menus; words don't.
        return keys.joined(separator: keys.contains { $0.count > 1 } ? " " : "")
    }

    public static func keys(for flags: CGEventFlags) -> [String] { symbols.filter { flags.contains($0.0) }.map(\.1) }

    /// What the key types on the current keyboard layout. Text Input Sources only answers on the main thread.
    @MainActor private static func typed(by keyCode: Int64) -> String {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "key \(keyCode)" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            var dead: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
            let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .controlCharacters)
            return status == noErr && !text.isEmpty ? text.uppercased() : "key \(keyCode)"
        }
    }
}

/// The keys Glide listens for.
public struct Shortcuts: Codable, Equatable, Sendable {
    public enum Action: CaseIterable, Sendable { case dictate, handsFree, pasteLast, cancel }

    public enum Problem: Error, Equatable {
        /// It would take a key you type with, or one that other shortcuts start with.
        case needsModifier, needsKey
        /// Glide pastes by pressing ⌘V itself.
        case paste
        case used(Action)
    }

    public private(set) var dictate = Shortcut.fn
    /// Double-tapping `dictate` always works too.
    public private(set) var handsFree: Shortcut?
    public private(set) var pasteLast = Shortcut(kVK_ANSI_V, [.maskControl, .maskCommand])
    public private(set) var cancel = Shortcut.escape

    public init() {}

    public subscript(action: Action) -> Shortcut? {
        switch action {
        case .dictate: dictate
        case .handsFree: handsFree
        case .pasteLast: pasteLast
        case .cancel: cancel
        }
    }

    @MainActor public mutating func set(_ action: Action, to shortcut: Shortcut) throws(Problem) {
        if shortcut.isModifier {
            guard action == .dictate else { throw .needsKey }
        } else if action != .cancel, !shortcut.isFunctionKey, shortcut.flags.subtracting(.maskShift).isEmpty {
            throw .needsModifier  // Cancel only takes its key during a dictation
        }
        guard shortcut.label != "⌘V" else { throw .paste }
        if let other = Action.allCases.first(where: { $0 != action && self[$0] == shortcut }) { throw .used(other) }
        switch action {
        case .dictate: dictate = shortcut
        case .handsFree: handsFree = shortcut
        case .pasteLast: pasteLast = shortcut
        case .cancel: cancel = shortcut
        }
    }

    public mutating func reset(_ action: Action) {
        let standard = Shortcuts()
        switch action {
        case .dictate: dictate = standard.dictate
        case .handsFree: handsFree = nil
        case .pasteLast: pasteLast = standard.pasteLast
        case .cancel: cancel = standard.cancel
        }
    }
}
