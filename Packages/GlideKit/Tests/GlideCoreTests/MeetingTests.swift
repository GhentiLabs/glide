import Testing
@testable import GlideCore

@Suite struct MeetingTests {
    typealias W = Meeting.Word

    @Test func wordsInterleaveByTimeAndVoicesNumberInOrder() {
        var meeting = Meeting(app: "Zoom")
        let you = [W("Morning", 0, 0.5), W("all", 0.6, 0.9), W("Thanks", 9, 9.4)]
        let call = [W("Hi", 2, 2.3), W("there", 2.4, 2.8), W("Can", 5, 5.2), W("we", 5.3, 5.4), W("start", 5.5, 5.9)]
        let turns = [Meeting.Turn("S7", 1.9, 3), Meeting.Turn("S2", 4.9, 6)]
        meeting.transcript(you: you, call: call, turns: turns)
        #expect(meeting.speakers == ["You", "Speaker 1", "Speaker 2"])
        #expect(meeting.lines.map(\.speaker) == [0, 1, 2, 0])
        #expect(meeting.lines.map(\.text) == ["Morning all", "Hi there", "Can we start", "Thanks"])
        #expect(meeting.lines[2].start == 5)
        #expect(meeting.plainText.hasPrefix("You: Morning all\nSpeaker 1: Hi there"))
    }

    @Test func aWordBetweenTurnsGoesToTheNearestAndPausesSplitLines() {
        var meeting = Meeting(app: "Meet")
        let call = [W("one", 0, 0.4), W("two", 0.5, 0.9), W("three", 3, 3.4), W("four", 7.2, 7.5)]
        meeting.transcript(you: [], call: call, turns: [Meeting.Turn("A", 0, 1), Meeting.Turn("B", 7, 8)])
        // "three" lies outside both turns and nearer A; the pause of over 2 s still gives it a line of its own.
        #expect(meeting.lines.map(\.text) == ["one two", "three", "four"])
        #expect(meeting.lines.map(\.speaker) == [1, 1, 2])
    }

    @Test func noCallAudioLeavesOnlyYou() {
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [W("Just", 0, 0.2), W("me", 0.3, 0.5)], call: [], turns: [])
        #expect(meeting.speakers == ["You"])
        #expect(meeting.lines.map(\.text) == ["Just me"])
    }
}
