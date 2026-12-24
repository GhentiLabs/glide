import AppKit
import Carbon.HIToolbox
import os

/// Inserts text at the cursor by pasting, then puts the user's clipboard back.
@MainActor
public enum Inserter {
    /// Marks our pasteboard write so clipboard managers skip it (nspasteboard.org).
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    public enum Check { case waiting, confirmed, unavailable, lostFocus }
    public enum Outcome: Equatable, Sendable {
        case confirmed, unverified, unread, unconfirmed, interrupted
    }

    static let readTimeout = Duration.seconds(4)
    // shortcut: a hidden field cannot acknowledge a paste, keep a buffer until it exposes text.
    private static let hiddenFieldWait = Duration.milliseconds(1500)
    private static let readGrace = Duration.milliseconds(300)
    private static var busy = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// The pasteboard can be read by a clipboard manager before the target reads it.
    public static func paste(_ text: String, to pid: pid_t, verify: () async -> Check) async -> Outcome {
        await paste(text, on: .general, verify: verify, canSend: {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
        }) {
            postCommandV(to: pid)
        }
    }

    static func paste(_ text: String, on board: NSPasteboard, timeout: Duration = readTimeout,
                      verify: () async -> Check = { .unavailable }, canSend: () -> Bool = { true },
                      send: () -> Void) async -> Outcome {
        // MainActor is reentrant. A second snapshot must never capture the first temporary paste.
        if busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        guard !Task.isCancelled, !text.isEmpty, canSend() else { return .interrupted }
        let version = board.changeCount
        let saved = snapshot(board)
        let provider = LazyText(text)
        let item = NSPasteboardItem()
        guard item.setDataProvider(provider, forTypes: [.string]),
              item.setData(Data(), forType: transient), item.setData(Data(), forType: concealed),
              board.changeCount == version, canSend() else { return .interrupted }
        var ours = board.clearContents()
        defer {
            if board.changeCount == ours {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        guard board.writeObjects([item]) else { return .interrupted }
        ours = board.changeCount
        guard canSend() else { return .interrupted }
        send()
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start + timeout
        var firstRead: ContinuousClock.Instant?
        while !Task.isCancelled {
            guard board.changeCount == ours else { return .interrupted }
            if provider.read {
                let read = firstRead ?? clock.now
                firstRead = read
                let check = await verify()
                guard !Task.isCancelled, board.changeCount == ours else { return .interrupted }
                switch check {
                case .confirmed: return .confirmed
                case .lostFocus: return .interrupted
                case .unavailable:
                    if clock.now >= deadline || (clock.now - start >= hiddenFieldWait && clock.now - read >= readGrace) {
                        return .unverified
                    }
                case .waiting: break
                }
            }
            if clock.now >= deadline { return firstRead == nil ? .unread : .unconfirmed }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return .interrupted
    }

    private static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
    }

    private static func postCommandV(to pid: pid_t) {
        let key = keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
        for event in [down, up] {
            event.flags = .maskCommand
            event.postToPid(pid)
        }
    }

    /// The key that types `character` with Command held in the current layout, so Dvorak and AZERTY users get a paste.
    private static func keyCode(for character: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> CGKeyCode? in
            let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(
                    layout, UInt16(code), UInt16(kUCKeyActionDisplay), UInt32((cmdKey >> 8) & 0xFF),
                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                if status == noErr, length == 1, let scalar = UnicodeScalar(chars[0]), Character(scalar) == character {
                    return CGKeyCode(code)
                }
            }
            return nil
        }
    }
}

/// Hands over the text when an app asks for it, and remembers that it asked.
private final class LazyText: NSObject, NSPasteboardItemDataProvider {
    let text: String
    private let served = OSAllocatedUnfairLock(initialState: false)
    var read: Bool { served.withLock { $0 } }

    init(_ text: String) { self.text = text }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if item.setString(text, forType: type) { served.withLock { $0 = true } }
    }
}
