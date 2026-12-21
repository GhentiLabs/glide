/// A recording listened to again, to tell a word Glide misheard from one the user changed their mind about.
public struct Hearing: Sendable {
    public enum Support: Sendable { case yes, no, unsure }

    /// What the recognizer heard, in order.
    public var words: [Meeting.Word]
    /// Whether the speaker said `text` where the recognizer heard the words in `range`. An empty range is a gap before that word.
    public var said: @Sendable (_ text: [String], _ range: Range<Int>) -> Support

    public init(words: [Meeting.Word], said: @escaping @Sendable (_ text: [String], _ range: Range<Int>) -> Support) {
        self.words = words
        self.said = said
    }
}
