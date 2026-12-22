import AppKit
import GlideCore
import Learning
import SwiftUI

/// A whole dictation with its changes marked, following along as the recording plays. The same text is edited in place while
/// there's a draft: Return saves, Escape cancels. Clicking a word plays from there either way.
struct TranscriptText: NSViewRepresentable {
    let record: DictationRecord
    /// The change to point out.
    let marked: Int?
    /// The word being said, counted in the text Glide wrote.
    let saying: Int?
    @Binding var draft: String?
    let save: () -> Void
    /// Nil without a recording.
    let play: ((Int) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TranscriptView {
        let view = TranscriptView(usingTextLayoutManager: false)  // TextKit 1 can highlight the word being said without an edit
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = false
        view.allowsUndo = true
        // What the user types is a correction, so nothing may change it.
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.insertionPointColor = NSColor(Tokens.tint)
        view.setAccessibilityLabel("Dictation")
        (view.isEditable, view.isSelectable) = (false, false)  // a selection takes the keys from the page
        return view
    }

    func updateNSView(_ view: TranscriptView, context: Context) {
        let coordinator = context.coordinator, final = record.finalText ?? record.refinedText
        coordinator.parent = self
        view.play = play
        if view.text != draft ?? final || coordinator.diff != record.diff || coordinator.marked != marked {
            (coordinator.diff, coordinator.marked) = (record.diff, marked)
            var shown = record
            if let draft, draft != final {  // a row that scrolled away mid-edit and came back
                shown.finalText = draft
                shown.diff = Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: draft)
            }
            view.textStorage?.setAttributedString(EditMarks.transcript(of: shown, marking: marked))
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            coordinator.undo.removeAllActions()
        }
        view.saying = saying
        guard view.isEditable != (draft != nil) else { return }
        (view.isEditable, view.isSelectable) = (draft != nil, draft != nil)
        view.window?.invalidateCursorRects(for: view)
        if draft != nil { Task { view.window?.makeFirstResponder(view) } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TranscriptView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < .infinity, let layout = view.layoutManager, let container = view.textContainer else { return nil }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TranscriptText
        var diff: [EditSpan]?
        var marked: Int?
        let undo = UndoManager()

        init(_ parent: TranscriptText) { self.parent = parent }

        func textDidChange(_ note: Notification) { parent.draft = (note.object as? TranscriptView)?.text }
        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textView(_ view: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            EditMarks.typed
        }

        func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline): parent.save()
            case #selector(NSResponder.cancelOperation): parent.draft = nil
            case #selector(NSResponder.insertTab): view.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab): view.window?.selectPreviousKeyView(nil)
            default: return false
            }
            return true
        }
    }
}

final class TranscriptView: NSTextView {
    var play: ((Int) -> Void)?
    /// What gets saved.
    var text: String { EditMarks.withoutPictures(string) }

    var saying: Int? {
        didSet {
            guard saying != oldValue, let layoutManager, let textStorage else { return }
            let all = NSRange(location: 0, length: textStorage.length)
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            guard let saying else { return }
            textStorage.enumerateAttribute(EditMarks.word, in: all) { word, range, _ in
                guard word as? Int == saying else { return }
                layoutManager.addTemporaryAttribute(.backgroundColor, value: NSColor(Tokens.tint.opacity(0.3)), forCharacterRange: range)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isEditable { super.mouseDown(with: event) }  // places the cursor or selects, and returns once the mouse is up
        guard event.clickCount == 1, selectedRange().length == 0, let word = word(at: convert(event.locationInWindow, from: nil)) else { return }
        play?(word)
    }

    /// New words have no place in the recording, so they play from the word before them.
    private func word(at point: CGPoint) -> Int? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(point) else { return nil }
        return (0...layoutManager.characterIndexForGlyph(at: glyph)).reversed().lazy
            .compactMap { textStorage.attribute(EditMarks.word, at: $0, effectiveRange: nil) as? Int }.first
    }

    override func resetCursorRects() {
        if isEditable { super.resetCursorRects() } else if play != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    // Plain text only, in and out, so no pictures or styles come along.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        pasteboard.setString(EditMarks.withoutPictures((string as NSString).substring(with: selectedRange())), forType: .string)
    }
}
