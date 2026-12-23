import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import HotkeyEngine

@MainActor @Suite struct HotkeyListenerTests {
    /// What a listener sent, once the main queue has delivered it.
    private final class Log: @unchecked Sendable {
        var actions: [HotkeyGesture.Action] = []
        var starts = 0
        var pastes = 0
        var presses: [HotkeyListener.Press] = []

        func delivered() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
    }

    private let log = Log()

    private func listener(_ change: (inout Shortcuts) throws -> Void = { _ in }) throws -> HotkeyListener {
        var shortcuts = Shortcuts()
        try change(&shortcuts)
        return HotkeyListener(shortcuts: shortcuts, onAction: { [log] in log.actions.append($0) }, onPasteLast: { [log] in log.pastes += 1 })
    }

    private func key(_ code: Int, _ flags: CGEventFlags = [], down: Bool = true, repeated: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)  // from a keyboard, not from this process
        return event
    }

    private func modifier(_ code: Int, _ flags: CGEventFlags) -> CGEvent {
        let event = key(code, flags)
        event.type = .flagsChanged
        return event
    }

    /// Right Option on its own: the shared flag, and the bit that says which one.
    private let rightOption = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)

    /// True when the event goes no further.
    private func swallows(_ listener: HotkeyListener, _ event: CGEvent) -> Bool { listener.handle(type: event.type, event: event) == nil }

    /// Waiting for a busy main thread cost the first words of a dictation.
    @Test func aPressStartsTheMicrophoneWithoutTheMainThread() async throws {
        let listener = HotkeyListener(
            onStart: { [log] in log.starts += 1 }, onAction: { [log] in log.actions.append($0) }, onPasteLast: {})
        // Nothing gives the main thread, which this test holds, a chance to run anything else.
        #expect(swallows(listener, modifier(kVK_Function, .maskSecondaryFn)))
        #expect(log.starts == 1)
        #expect(log.actions.isEmpty)
        _ = swallows(listener, modifier(kVK_Function, []))
        #expect(log.starts == 1)
        await log.delivered()
        #expect(log.actions == [.start, .cancel])
    }

    @Test func fnNeverReachesTheAppInFront() async throws {
        let listener = try listener()
        // The Globe key macOS adds after a tap opens the emoji picker; a repeated edge must not slip through either.
        #expect(swallows(listener, key(179)))
        #expect(swallows(listener, key(179, down: false)))
        #expect(swallows(listener, modifier(kVK_Function, .maskSecondaryFn)))
        #expect(swallows(listener, modifier(kVK_Function, .maskSecondaryFn)))
        #expect(swallows(listener, modifier(kVK_Function, [])))
        #expect(!swallows(listener, key(kVK_ANSI_A)))  // other keys pass
        await log.delivered()
        #expect(log.actions == [.start, .cancel])
    }

    @Test func fnIsLeftAloneOnceAnotherKeyDictates() async throws {
        let listener = try listener { try $0.set(.dictate, to: Shortcut(kVK_F5)) }
        #expect(!swallows(listener, modifier(kVK_Function, .maskSecondaryFn)))
        #expect(!swallows(listener, key(179)))
        // F keys are marked as fn even on a keyboard without one.
        #expect(swallows(listener, key(kVK_F5, .maskSecondaryFn)))
        #expect(swallows(listener, key(kVK_F5, .maskSecondaryFn, repeated: true)))
        try await Task.sleep(for: .seconds(HotkeyGesture.tapLimit + 0.05))
        #expect(swallows(listener, key(kVK_F5, .maskSecondaryFn, down: false)))
        await log.delivered()
        #expect(log.actions == [.start, .submit])
    }

    @Test func aModifierDictatesUntilItIsUsedWithAnotherKey() async throws {
        let listener = try listener { try $0.set(.dictate, to: Shortcut(kVK_RightOption)) }
        #expect(!swallows(listener, modifier(kVK_RightOption, rightOption)))
        #expect(!swallows(listener, key(kVK_ANSI_E, rightOption)))
        #expect(!swallows(listener, modifier(kVK_RightOption, [])))
        // The left one, and the right one after Command, are other shortcuts.
        #expect(!swallows(listener, modifier(kVK_Option, CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20))))
        #expect(!swallows(listener, modifier(kVK_RightOption, rightOption.union(.maskCommand))))
        await log.delivered()
        #expect(log.actions == [.start, .cancel])
    }

    @Test func aCombinationHoldsUntilItsKeyLifts() async throws {
        let listener = try listener { try $0.set(.dictate, to: Shortcut(kVK_Space, .maskControl)) }
        #expect(!swallows(listener, key(kVK_Space)))
        #expect(!swallows(listener, key(kVK_Space, down: false)))
        #expect(swallows(listener, key(kVK_Space, .maskControl)))
        // Control lifts first; the spaces that follow must not be typed.
        #expect(swallows(listener, key(kVK_Space, repeated: true)))
        #expect(swallows(listener, key(kVK_Escape)))
        #expect(swallows(listener, key(kVK_Space, down: false)))
        #expect(!swallows(listener, key(kVK_Escape)))
        await log.delivered()
        #expect(log.actions == [.start, .cancel])
    }

    @Test func aKeyLiftedWhilePausedDoesNotStayDown() async throws {
        let listener = try listener { try $0.set(.dictate, to: Shortcut(kVK_ANSI_D, .maskAlternate)) }
        #expect(swallows(listener, key(kVK_ANSI_D, .maskAlternate)))
        listener.setPaused(true)
        #expect(!swallows(listener, key(kVK_ANSI_D, down: false)))
        listener.setPaused(false)
        #expect(!swallows(listener, key(kVK_ANSI_D)))  // just typing
        await log.delivered()
        #expect(log.actions == [.start])
    }

    @Test func handsFreeHasItsOwnShortcut() async throws {
        let listener = try listener { try $0.set(.handsFree, to: Shortcut(kVK_Space, .maskSecondaryFn)) }
        // Pressed while fn is held, it keeps that recording going after fn lifts.
        _ = swallows(listener, modifier(kVK_Function, .maskSecondaryFn))
        #expect(swallows(listener, key(kVK_Space, .maskSecondaryFn)))
        _ = swallows(listener, modifier(kVK_Function, []))
        await log.delivered()
        #expect(log.actions == [.start, .latchHandsFree])
        // Escape still works while a modifier is down.
        #expect(swallows(listener, key(kVK_Escape, .maskShift)))
        await log.delivered()
        #expect(log.actions == [.start, .latchHandsFree, .cancel])
    }

    @Test func pasteLastMoves() async throws {
        let listener = try listener { try $0.set(.pasteLast, to: Shortcut(kVK_ANSI_P, [.maskAlternate, .maskCommand])) }
        #expect(!swallows(listener, key(kVK_ANSI_V, [.maskControl, .maskCommand])))
        #expect(swallows(listener, key(kVK_ANSI_P, [.maskAlternate, .maskCommand])))
        #expect(swallows(listener, key(kVK_ANSI_P, [.maskAlternate, .maskCommand], repeated: true)))
        await log.delivered()
        #expect(log.pastes == 1)
    }

    @Test func pickingTakesEveryKeyAndStartsNothing() async throws {
        let listener = try listener()
        listener.pick { [log] in log.presses.append($0) }
        #expect(swallows(listener, modifier(kVK_Function, .maskSecondaryFn)))
        #expect(swallows(listener, modifier(kVK_Function, [])))
        #expect(swallows(listener, modifier(kVK_RightOption, rightOption)))
        #expect(swallows(listener, key(kVK_ANSI_D, rightOption)))
        #expect(swallows(listener, key(kVK_ANSI_D, rightOption, repeated: true)))
        #expect(swallows(listener, modifier(kVK_RightOption, [])))
        await log.delivered()
        #expect(log.presses == [
            .holding(.maskSecondaryFn), .shortcut(.fn), .holding(.maskAlternate), .shortcut(Shortcut(kVK_ANSI_D, .maskAlternate)), .holding([]),
        ])
        #expect(log.actions.isEmpty)
        listener.pick(nil)
        #expect(swallows(listener, key(179)))  // the one macOS sends after the fn that was just picked
        #expect(!swallows(listener, key(kVK_ANSI_D, rightOption)))
    }

    @Test func glidesOwnPasteDoesNotInterruptAHold() async throws {
        let listener = try listener { try $0.set(.dictate, to: Shortcut(kVK_RightCommand)) }
        _ = swallows(listener, modifier(kVK_RightCommand, CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)))
        let paste = key(kVK_ANSI_V, .maskCommand)
        paste.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        #expect(!swallows(listener, paste))
        await log.delivered()
        #expect(log.actions == [.start])
    }

    @Test func pickedShortcutsAreSavedAndCanBeReset() throws {
        var shortcuts = Shortcuts()
        try shortcuts.set(.dictate, to: Shortcut(kVK_RightOption))
        try shortcuts.set(.handsFree, to: Shortcut(kVK_Space, .maskSecondaryFn))
        try shortcuts.set(.pasteLast, to: Shortcut(kVK_ANSI_P, [.maskAlternate, .maskCommand]))
        try shortcuts.set(.cancel, to: Shortcut(kVK_F6))
        var saved = try JSONDecoder().decode(Shortcuts.self, from: JSONEncoder().encode(shortcuts))
        #expect(saved == shortcuts)
        for action in Shortcuts.Action.allCases { saved.reset(action) }
        #expect(saved == Shortcuts())
    }

    @Test func shortcutsThatWouldBreakTypingAreRefused() {
        var shortcuts = Shortcuts()
        #expect(throws: Shortcuts.Problem.needsModifier) { try shortcuts.set(.dictate, to: Shortcut(kVK_ANSI_A, .maskShift)) }
        #expect(throws: Shortcuts.Problem.needsKey) { try shortcuts.set(.pasteLast, to: Shortcut(kVK_RightCommand)) }
        #expect(throws: Shortcuts.Problem.paste) { try shortcuts.set(.dictate, to: Shortcut(kVK_ANSI_V, .maskCommand)) }
        #expect(throws: Shortcuts.Problem.used(.pasteLast)) { try shortcuts.set(.handsFree, to: Shortcut(kVK_ANSI_V, [.maskControl, .maskCommand])) }
        #expect(shortcuts == Shortcuts())
        #expect(Shortcut(kVK_Space, [.maskControl, .maskAlternate]).label == "⌃ ⌥ space")
        #expect(shortcuts.pasteLast.label == "⌃⌘V")
    }
}
