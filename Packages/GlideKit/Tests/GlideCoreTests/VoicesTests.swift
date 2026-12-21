import Foundation
import Testing
@testable import GlideCore

@Suite struct VoicesTests {
    let priya = Voice(name: "Priya", prints: [[1, 0, 0], [0.8, 0.6, 0]])
    let sam = Voice(name: "Sam", prints: [[0, 0, 1]])

    @Test func distanceIsZeroForTheSameVoiceAndLargeForUnusablePrints() {
        #expect(Voices.distance([1, 2, 3], [2, 4, 6]) < 0.0001)
        #expect(abs(Voices.distance([1, 0], [0, 1]) - 1) < 0.0001)
        #expect(Voices.distance([], []) == 2)
        #expect(Voices.distance([1, 0], [1, 0, 0]) == 2)
        #expect(Voices.distance([0, 0], [1, 0]) == 2)
    }

    @Test func aVoiceIsAsNearAsItsNearestPrint() {
        // Far from Priya's first print, right on her second.
        let found = Voices.match([[0.8, 0.6, 0], [0, 0.1, 1]], in: [priya, sam], within: 0.1)
        #expect(found.map { $0?.name } == ["Priya", "Sam"])
    }

    @Test func aStrangerAndASpeakerWithNoPrintStayUnnamed() {
        let found = Voices.match([[0, 1, 0], []], in: [priya, sam], within: 0.1)
        #expect(found.map { $0?.name } == [nil, nil])
    }

    @Test func oneVoiceNamesOnlyTheNearerOfTwoSpeakers() {
        let found = Voices.match([[0.9, 0.3, 0], [1, 0.01, 0]], in: [priya, sam], within: 0.2)
        #expect(found.map { $0?.name } == [nil, "Priya"])
    }
}

@Suite struct MediaLinkTests {
    @Test func onlyWebLinksPass() {
        #expect(MediaLink.url(" https://www.youtube.com/watch?v=abc123 ")?.absoluteString == "https://www.youtube.com/watch?v=abc123")
        #expect(MediaLink.url("http://example.com/episode.mp3") != nil)
        for bad in ["", "example.com/video", "file:///etc/passwd", "ftp://example.com/a.mp3", "--exec=rm", "-o /tmp/x", "https://", "javascript:alert(1)"] {
            #expect(MediaLink.url(bad) == nil, "\(bad)")
        }
    }

    @Test func theLinkIsTheLastArgumentAfterTheOptionsEnd() throws {
        let link = try #require(MediaLink.url("https://example.com/watch?v=1&list=2"))
        let arguments = MediaLink.arguments(link, into: URL(fileURLWithPath: "/tmp/meeting"))
        #expect(arguments.suffix(2) == ["--", "https://example.com/watch?v=1&list=2"])
        #expect(arguments.contains("--no-playlist"))
        #expect(arguments.contains("/tmp/meeting/download.%(ext)s"))
    }
}
