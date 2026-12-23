import Foundation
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

    @Test func aLongMonologueBreaksAtSentenceEndsWithoutLosingWords() {
        var meeting = Meeting(app: "Zoom")
        let words = (0..<40).map { W($0 == 19 ? "end." : "word", Double($0), Double($0 + 1)) }
        meeting.transcript(you: words, call: [], turns: [])
        #expect(meeting.lines.map(\.start) == [0, 20])
        #expect(meeting.lines.map(\.text).joined(separator: " ") == words.map(\.text).joined(separator: " "))
    }

    /// `text` said at three words a second from `start`.
    private func say(_ text: String, at start: TimeInterval) -> [W] {
        text.split(separator: " ").enumerated().map { W(String($1), start + Double($0) / 3, start + Double($0) / 3 + 0.3) }
    }

    /// Without headphones the microphone hears the call too, a moment late and a little garbled.
    @Test func theCallPlayingFromTheSpeakersIsntYou() {
        var meeting = Meeting(app: "Zoom")
        let call = say("Good morning, thanks for joining. Shall we go through the checklist first?", at: 0) + say("Great.", at: 9)
        let mic = say("Good morning, thanks for jogging. Shall we go threw a checklist first?", at: 0.15)
            + say("Sure, the landing page is finished.", at: 5.5) + say("great", at: 9.2) + say("Ready when you are.", at: 12)
        meeting.transcript(you: mic, call: call, turns: [])
        #expect(meeting.lines.filter { $0.speaker == 0 }.map(\.text) == ["Sure, the landing page is finished.", "Ready when you are."])
        #expect(meeting.lines.filter { $0.speaker == 1 }.map(\.text) == ["Good morning, thanks for joining. Shall we go through the checklist first?", "Great."])
    }

    /// On a busy Mac one track can end up over a second behind the other.
    @Test func echoIsFoundWhenTheTracksDriftApart() {
        let call = say("the landing page is finished and the screenshots went to design yesterday", at: 0)
        for drift in [-1.5, 1.5] {
            #expect(Meeting.withoutEcho(say("the landing page is finished and the screens went to design yesterday", at: 10 + drift), of: call.map { W($0.text, $0.start + 10, $0.end + 10) }).isEmpty)
        }
        let answer = say("to design yesterday", at: 5.5)  // three words back is an answer
        #expect(Meeting.withoutEcho(answer, of: call) == answer)
    }

    /// What the user says stays, whether they share a few words with the call, repeat it later, or carry straight on from it.
    @Test func whatYouSayOverTheCallStays() {
        let call = say("we can publish it on Thursday as planned", at: 0)
        let over = say("yes but we should ask the design team", at: 0.4), later = say("we can publish it on Thursday", at: 6)
        #expect(Meeting.withoutEcho(over, of: call) == over)
        #expect(Meeting.withoutEcho(later, of: call) == later)
        #expect(Meeting.withoutEcho(say("yes totally", at: 0.1), of: say("yes it is", at: 0)) == say("yes totally", at: 0.1))
        let answer = say("we can publish it on Thursday as planned perfect thank you so much", at: 0.1)
        #expect(Meeting.withoutEcho(answer, of: call).map(\.text) == ["perfect", "thank", "you", "so", "much"])
        #expect(Meeting.withoutEcho(over, of: []) == over)
    }

    /// Ana's voice is split in two, and Ben only agrees with her, too briefly for Zoom's mark to reach him.
    @Test func voicesGetTheNamesZoomShowed() {
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [W("Hello", 0, 3)], call: [W("First", 4, 9), W("Yeah", 10, 10.6), W("Second", 12, 16), W("Third", 20, 24)],
                           turns: [.init("a", 4, 9), .init("b", 10, 10.6), .init("c", 12, 16), .init("d", 20, 24)])
        let talking: [Meeting.Turn] = [.init("", 0, 4), .init("Ana", 4, 16.5), .init("", 16.5, 20), .init("Cam", 20, 24)]
        #expect(meeting.names(from: talking) == [1: "Ana", 3: "Ana", 4: "Cam"])
        // Told there are four people, the two voices stay two.
        meeting.speakerCount = 4
        #expect(meeting.names(from: talking) == [1: "Ana", 4: "Cam"])
        // Neither name covers enough of what one voice said.
        #expect(meeting.names(from: [.init("Ana", 4, 7), .init("Cam", 7, 9)]).isEmpty)
        meeting.microphoneOnly = true
        #expect(meeting.names(from: talking).isEmpty)
    }

    @Test func aCallStillGoingOnShowsWhoIsTalking() {
        var meeting = Meeting(app: "Zoom")
        meeting.liveTranscript(you: [W("Hello", 0, 1)], call: [W("Hi", 2, 3), W("Morning", 6, 7), W("all", 9.1, 9.4), W("So", 11.5, 12)],
                               talking: [.init("Ana", 1.5, 5), .init("Ben", 5, 9), .init("", 9, 13)])
        #expect(meeting.plainText == "You: Hello\nAna: Hi\nBen: Morning\nBen: all\nOthers: So")
        meeting.liveTranscript(you: [], call: [W("Hi", 2, 3)], talking: [])
        #expect(meeting.plainText == "Others: Hi")
    }

    @Test func noCallAudioLeavesOnlyYou() {
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [W("Just", 0, 0.2), W("me", 0.3, 0.5)], call: [], turns: [])
        #expect(meeting.speakers == ["You"])
        #expect(meeting.lines.map(\.text) == ["Just me"])
    }

    @Test func oneTrackHasNoYouAndKeepsEachVoiceprint() {
        var meeting = Meeting(app: "Import", title: "Interview")
        let words = [W("Welcome", 0, 0.5), W("back", 0.6, 0.9), W("Thanks", 2, 2.4)]
        meeting.transcript(you: nil, call: words, turns: [Meeting.Turn("S2", 0, 1), Meeting.Turn("S1", 1.9, 3)], prints: ["S1": [1, 0], "S2": [0, 1]])
        #expect(meeting.name == "Interview")
        #expect(meeting.speakers == ["Speaker 1", "Speaker 2"])
        #expect(meeting.prints == [[0, 1], [1, 0]])
        #expect(meeting.lines.map(\.speaker) == [0, 1])
        #expect(meeting.lines[0].end == 0.9)
    }

    @Test func aCallKeepsAnEmptyVoiceprintForYou() {
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [W("Hi", 0, 0.2)], call: [W("Hello", 1, 1.3)], turns: [Meeting.Turn("S1", 1, 2)], prints: ["S1": [1, 0]])
        #expect(meeting.name == "Zoom call")
        #expect(meeting.prints == [[], [1, 0]])
    }

    /// Three voices, the third of them really the first again.
    private func three() -> Meeting {
        var meeting = Meeting(app: "Import", title: "Panel")
        let words = [W("a", 0, 1), W("b", 2, 3), W("c", 4, 5), W("d", 6, 7)]
        let turns = [Meeting.Turn("A", 0, 1), Meeting.Turn("B", 2, 3), Meeting.Turn("C", 4, 5), Meeting.Turn("B", 6, 7)]
        meeting.transcript(you: nil, call: words, turns: turns, prints: ["A": [1], "B": [2], "C": [3]])
        return meeting
    }

    @Test func namingTwoSpeakersTheSameMakesThemOne() {
        var meeting = three()
        meeting.name(0, " Priya ")
        meeting.name(2, "priya")
        #expect(meeting.speakers == ["Priya", "Speaker 2"])
        #expect(meeting.prints == [[1], [2]])
        #expect(meeting.lines.map(\.speaker) == [0, 1, 0, 1])
        meeting.name(1, "  ")  // a blank name keeps the last one
        #expect(meeting.speakers == ["Priya", "Speaker 2"])
    }

    @Test func movingASpeakersOnlyLineRemovesThem() {
        var meeting = three()
        meeting.move(line: 0, to: 1)
        #expect(meeting.speakers == ["Speaker 2", "Speaker 3"])
        #expect(meeting.prints == [[2], [3]])
        #expect(meeting.lines.map(\.speaker) == [0, 0, 1, 0])
        meeting.move(line: 9, to: 0)  // no such line
        meeting.move(line: 0, to: 9)  // no such speaker
        #expect(meeting.lines.map(\.speaker) == [0, 0, 1, 0])
    }

    @Test func youStayInACallWithNothingLeftToSay() {
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [W("Hi", 0, 0.2)], call: [W("Hello", 1, 1.3)], turns: [Meeting.Turn("S1", 1, 2)])
        meeting.move(line: 0, to: 1)
        meeting.name(0, "Someone")  // the microphone's speaker is not renamed
        #expect(meeting.speakers == ["You", "Speaker 1"])
        #expect(meeting.lines.map(\.speaker) == [1, 1])
    }

    @Test func aMeetingSavedBeforeVoicesWereKeptStillOpens() throws {
        let saved = #"{"id":"6F1B3C1E-0000-4000-8000-000000000001","start":0,"app":"Zoom","duration":60,"speakers":["You","Priya"],"lines":[{"speaker":1,"start":2,"text":"Hello"}],"transcribed":10}"#
        let meeting = try JSONDecoder().decode(Meeting.self, from: Data(saved.utf8))
        #expect(meeting.name == "Zoom call")
        #expect(meeting.prints == nil)
        #expect(meeting.lines.first?.end == nil)
        #expect(meeting.plainText == "Priya: Hello")
    }

    @Test func onlyUntouchedLabelsCountAsUnnamed() {
        #expect(Meeting.unnamed("Speaker 3"))
        #expect(!Meeting.unnamed("Speaker of the House"))
        #expect(!Meeting.unnamed("Priya"))
    }

    @Test func exportNamesAreSafeAndNeverShared() throws {
        let noon = Date(timeIntervalSince1970: 1_797_854_400)  // 2026-12-21 12:00 UTC
        func meeting(_ title: String, done: Bool = true) -> Meeting {
            var meeting = Meeting(start: noon, app: "Import", title: title)
            meeting.speakers = ["Priya"]
            meeting.lines = [.init(speaker: 0, start: 0, end: 1, text: "Hello.")]
            if done { meeting.transcribed = noon }
            return meeting
        }
        let files = Meeting.files(
            [meeting("Q1/Q2: plan"), meeting("Standup"), meeting("standup"), meeting("Standup 2"), meeting("Waiting", done: false)],
            timeZone: try #require(TimeZone(identifier: "UTC")))
        #expect(files.map(\.name) == [
            "2026-12-21 Q1-Q2- plan.txt", "2026-12-21 Standup.txt", "2026-12-21 standup 2.txt", "2026-12-21 Standup 2 2.txt",
        ])
        #expect(files[0].text.hasPrefix("Q1/Q2: plan\n"))
        #expect(files[0].text.hasSuffix("\n\nPriya: Hello.\n"))
    }
}
