import Foundation

/// One dictation, as history and learning see it.
public struct DictationRecord: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var time: Date
    /// Bundle identifier of the app the text went into.
    public var app: String?
    /// Nil on earlier records and when the default prompt was used.
    public var style: WritingStyle?
    /// The recognizer's exact return value, before trimming or contextual spelling. Missing on older records.
    public package(set) var recognizerTranscript: String?
    /// Input to cleanup after contextual spelling. Existing labels and training references use this stage.
    public var rawTranscript: String
    /// After the rules layer; what was pasted.
    public var refinedText: String
    /// The field's text once the user stopped editing, if it could be tracked.
    public var finalText: String?
    /// The transcript with its misheard words put right, once the user has vouched for which those are.
    public var saidText: String?
    public var diff: [EditSpan]
    public var verdict: Verdict
    public var skipReason: SkipReason?
    /// Where `finalText` came from. An edit in Glide's history outranks one read from the field.
    public var finalSource: FinalSource?
    /// How the field was read, for the per-app tracking report.
    public var fieldKind: FieldKind?
    /// The labeller version that produced `diff`, so labels can be rebuilt.
    public var labellerVersion: Int?
    /// The user marked this as not a correction; it never trains anything.
    public var excluded: Bool?
    /// The user checked a fix Glide had doubts about and said it's right.
    public var confirmed: Bool?
    /// Training couldn't fit it while it fit the rest, which usually means it disagrees with the user's other fixes.
    public var hardToLearn: Bool?
    /// Last change on any device; the newer copy wins when two devices change one record.
    public var modified: Date?

    public init(
        id: UUID = UUID(), time: Date = .now, app: String?, recognizerTranscript: String? = nil,
        rawTranscript: String, refinedText: String,
        finalText: String? = nil, diff: [EditSpan] = [], verdict: Verdict = .pending, skipReason: SkipReason? = nil
    ) {
        self.id = id
        self.time = time
        self.app = app
        self.recognizerTranscript = recognizerTranscript
        self.rawTranscript = rawTranscript
        self.refinedText = refinedText
        self.finalText = finalText
        self.diff = diff
        self.verdict = verdict
        self.skipReason = skipReason
    }

    /// A name may only occur in the recognizer output before Glide corrects it.
    public func matchesTranscript(_ query: String) -> Bool {
        query.isEmpty || [finalText, refinedText, rawTranscript, recognizerTranscript].contains {
            $0?.localizedCaseInsensitiveContains(query) == true
        }
    }
}

/// One changed run of words between the pasted text and the final text.
public struct EditSpan: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The user put back words the rules or refiner changed.
        case restored
        case formatting, cleanup, misheard, rewrite, addition
    }

    /// Word range in the pasted text; empty for a pure insertion.
    public var pastedWords: Range<Int>
    /// Word range in the final text; empty for a pure deletion.
    public var finalWords: Range<Int>
    public var before: String
    public var after: String
    public var kind: Kind
    /// It sounds like a mishearing but the recording doesn't bear that out, so it waits for the user before teaching a word.
    public var unclear: Bool?
    /// The user picked `kind`, so it stays when labels are redone.
    public var chosen: Bool?

    public init(pastedWords: Range<Int>, finalWords: Range<Int>, before: String, after: String, kind: Kind) {
        self.pastedWords = pastedWords
        self.finalWords = finalWords
        self.before = before
        self.after = after
        self.kind = kind
    }

    /// Why the user changed something, which decides what it teaches.
    public enum Cause: CaseIterable, Sendable {
        /// The recognizer wrote something they didn't say. Teaches the dictionary.
        case misheard
        /// A writing correction, excluded from speech training.
        case cleanup
        /// They changed their mind. Teaches nothing.
        case mine
    }

    /// Nil while it's unclear.
    public var cause: Cause? {
        if unclear == true { return nil }
        return switch kind {
        case .misheard: .misheard
        case .restored, .formatting, .cleanup: .cleanup
        case .rewrite, .addition: .mine
        }
    }

    /// The span with the cause the user picked.
    public func decided(_ cause: Cause) -> EditSpan {
        var span = settled
        span.chosen = true
        guard cause != self.cause else { return span }
        span.kind = switch cause {
        case .misheard: .misheard
        case .cleanup: .cleanup
        case .mine: before.isEmpty ? .addition : .rewrite
        }
        return span
    }

    /// The span as a mishearing, if the user were to say it's right.
    public var settled: EditSpan {
        var span = self
        span.unclear = nil
        return span
    }

    /// The span once the user has said it's right, which is the same as picking the cause it shows.
    public var agreed: EditSpan { settled.cause.map(settled.decided) ?? settled }
}

public enum Verdict: String, Codable, Sendable {
    /// Still being tracked.
    case pending
    /// Left as pasted.
    case untouched
    case edited
    /// Could not be tracked; see the skip reason.
    case skipped
}

public enum SkipReason: String, Codable, Sendable {
    case fieldUnreadable
    case passwordField
    case pastedTextNotFound
    case focusLost
    case replacedByNewDictation
    /// Learning from edits is off, so nothing after the paste was read.
    case learningOff
}

public enum FinalSource: String, Codable, Sendable { case field, history }

public enum FieldKind: String, Codable, Sendable { case native, web, terminal }
