import AppKit
import EditTracker
import Testing
@testable import Inserter

@MainActor @Suite(.serialized) struct InserterTests {
    @Test func delayedPasteCannotReadThePreviousClipboard() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("old text", forType: .string)
        var reader: Task<String?, Never>?
        _ = await Inserter.paste("new text", on: board) {
            reader = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1250))
                return board.string(forType: .string)
            }
        }
        #expect(await reader?.value == "new text")
        #expect(board.string(forType: .string) == "old text")
    }

    @Test func overlappingPastesRestoreTheUsersClipboard() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var received: [String] = []
        let first = Task { @MainActor in
            _ = await Inserter.paste("first", on: board) {
                received.append(board.string(forType: .string) ?? "")
            }
        }
        while received.isEmpty { await Task.yield() }
        _ = await Inserter.paste("second", on: board) {
            received.append(board.string(forType: .string) ?? "")
        }
        await first.value
        #expect(received == ["first", "second"])
        #expect(board.string(forType: .string) == "original")
    }

    @Test func slowReaderGetsTheDictationNotTheOldClipboard() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        board.clearContents()
        board.setString("user's clipboard", forType: .string)
        var got: String?
        let read = await Inserter.paste("dictated text", on: board) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                got = board.string(forType: .string)
            }
        }
        #expect(read == .unverified)
        #expect(got == "dictated text")
        #expect(board.string(forType: .string) == "user's clipboard")
        board.releaseGlobally()
    }

    @Test func appThatReadsTwiceGetsTheDictationBothTimes() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        board.clearContents()
        board.setString("user's clipboard", forType: .string)
        var reads: [String?] = []
        _ = await Inserter.paste("dictated text", on: board) {
            Task { @MainActor in
                reads.append(board.string(forType: .string))
                try? await Task.sleep(for: .milliseconds(150))
                reads.append(board.string(forType: .string))
            }
        }
        #expect(reads == ["dictated text", "dictated text"])
        #expect(board.string(forType: .string) == "user's clipboard")
        board.releaseGlobally()
    }

    @Test func unreadPasteTimesOutAndRestores() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        board.clearContents()
        board.setString("user's clipboard", forType: .string)
        // The field already contained a match before anyone read this paste.
        let read = await Inserter.paste("dictated text", on: board, timeout: .milliseconds(100), verify: { .confirmed }) {}
        #expect(read == .unread)
        #expect(board.string(forType: .string) == "user's clipboard")
        board.releaseGlobally()
    }

    @Test func earlyClipboardReadInAnUnobservableApp() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("old", forType: .string)
        var reader: Task<String?, Never>?
        let result = await Inserter.paste("new", on: board) {
            _ = board.string(forType: .string)
            reader = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                return board.string(forType: .string)
            }
        }
        #expect(result == .unverified)
        #expect(await reader?.value == "new")
        #expect(board.string(forType: .string) == "old")
    }

    @Test func cancellationAfterTheFirstReadMustNotRequestAnInsertionRetry() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("old", forType: .string)
        let task = Task { @MainActor in
            await Inserter.paste("new", on: board, verify: { .waiting }) {
                _ = board.string(forType: .string)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        #expect(await task.value == .interrupted)
        #expect(board.string(forType: .string) == "old")
    }

    @Test func aClipboardManagerReadingFirstDoesNotFinishThePaste() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("prior value", forType: .string)
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        view.string = "prefix: "
        view.setSelectedRange(NSRange(location: 8, length: 0))
        let result = await Inserter.paste("new 🪶 text", on: board, verify: {
            view.string == "prefix: new 🪶 text" ? .confirmed : .waiting
        }) {
            #expect(board.string(forType: .string) == "new 🪶 text")
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                #expect(view.readSelection(from: board))
            }
        }
        #expect(result == .confirmed)
        #expect(view.string == "prefix: new 🪶 text")
        #expect(board.string(forType: .string) == "prior value")
    }

    @Test func newClipboardContentsWinAndDoNotCountAsDelivery() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let outcome = await Inserter.paste("dictation", on: board) {
            _ = board.string(forType: .string)
            board.clearContents()
            board.setString("my new copy", forType: .string)
        }
        #expect(outcome == .interrupted)
        #expect(board.string(forType: .string) == "my new copy")
    }

    @Test func losingFocusDoesNotSendOrOverwriteTheClipboard() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        board.setString("my copy", forType: .string)
        let outcome = await Inserter.paste("do not send", on: board, canSend: { false }) {
            Issue.record("Sent Command-V to the wrong application")
        }
        #expect(outcome == .interrupted)
        #expect(board.string(forType: .string) == "my copy")
    }

    @Test func readingAloneIsNotAConfirmedInsertion() async {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        let outcome = await Inserter.paste("text", on: board, timeout: .milliseconds(100), verify: { .waiting }) {
            _ = board.string(forType: .string)
        }
        #expect(outcome == .unconfirmed)
        #expect(board.string(forType: .string) == nil)
    }

    /// Pastes into a field that reads `before`, then `after` once something has read the clipboard.
    private func paste(_ text: String, before: String, after: String) async -> Inserter.Outcome {
        let board = NSPasteboard(name: .init("glide.test.\(UUID())"))
        defer { board.releaseGlobally() }
        var field = before
        return await Inserter.paste(text, on: board, timeout: .milliseconds(200), verify: {
            EditTracker.Landing(text, in: field, cursor: nil, before: before) == nil ? .waiting : .confirmed
        }) {
            _ = board.string(forType: .string)
            field = after
        }
    }

    @Test(arguments: [
        ("❯ ", "❯ [Pasted text #1]"),
        ("❯ ", "❯ [Pasted text #1 +3 lines]"),
        ("❯ look at ", "❯ look at [Pasted text\n  #1]"),
        ("❯ [Pasted text #1]", "❯ [Pasted text #1][Pasted text #2]"),
        ("> [Pasted text #1]\n❯ ", "● Reading files\n❯ [Pasted text #2]"),
        ("❯ [Pasted ~4 lines]", "❯ [Pasted ~4 lines] [Pasted ~4 lines]"),
        ("❯ [Pasted text #1]", "❯ long dictation"),
        ("❯ long dictation", "❯ long dictation long dictation"),
    ])
    func newWordsOrANewPlaceholderConfirmThePaste(before: String, after: String) async {
        #expect(await paste("long dictation", before: before, after: after) == .confirmed)
    }

    @Test(arguments: [
        ("❯ [Pasted text #1]", "❯ [Pasted text #1]"),
        ("❯ [Pasted text #1]", "● Reading files\n❯ [Pasted text #1]"),
        ("> [Pasted text #1]\n❯ [Pasted text #2]", "● Done\n❯ [Pasted text #2]"),
        ("❯ long dictation", "● Reading files\n❯ long dictation"),
        ("● Reading\n❯ ", "● Reading files [1/2]\n❯ "),
    ])
    func whatWasAlreadyThereOrOtherOutputDoesNotConfirmThePaste(before: String, after: String) async {
        #expect(await paste("long dictation", before: before, after: after) == .unconfirmed)
    }
}
