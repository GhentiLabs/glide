import CoreGraphics
import Testing
@testable import HotkeyEngine

@Suite struct HotkeyListenerTests {
    private func key(_ code: CGKeyCode, down: Bool) -> CGEvent { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)! }

    private func fn(down: Bool) -> CGEvent {
        let event = key(63, down: down)
        event.type = .flagsChanged
        event.flags = down ? .maskSecondaryFn : []
        return event
    }

    @Test func fnNeverReachesTheAppInFront() {
        let listener = HotkeyListener(onAction: { _ in }, onPasteLast: {})
        // The Globe key macOS adds after a tap opens the emoji picker; a repeated edge must not slip through either.
        #expect(listener.handle(type: .keyDown, event: key(179, down: true)) == nil)
        #expect(listener.handle(type: .keyUp, event: key(179, down: false)) == nil)
        #expect(listener.handle(type: .flagsChanged, event: fn(down: true)) == nil)
        #expect(listener.handle(type: .flagsChanged, event: fn(down: true)) == nil)
        #expect(listener.handle(type: .flagsChanged, event: fn(down: false)) == nil)
        #expect(listener.handle(type: .keyDown, event: key(0, down: true)) != nil)  // other keys pass
    }
}
