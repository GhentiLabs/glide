import Foundation
import GlideCore
import Testing
@testable import Store

@MainActor @Suite struct MeetingStoreTests {
    @Test func meetingsSurviveARelaunchAndDeleteTakesTheAudio() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MeetingStore(directory: directory)
        var meeting = Meeting(start: Date(timeIntervalSince1970: 1_000), app: "Zoom")
        meeting.transcript(you: [.init("Hi", 0, 0.2)], call: [.init("Hello", 1, 1.3)], turns: [.init("S1", 1, 2)])
        store.save(meeting)
        store.save(Meeting(start: Date(timeIntervalSince1970: 2_000), app: "Meet"))
        store.rename(meeting.id, speaker: 1, to: "  Priya ")
        store.rename(meeting.id, speaker: 1, to: " ")  // a blank name keeps the last one
        try FileManager.default.createDirectory(at: store.audioFolder(meeting.id), withIntermediateDirectories: true)

        let reopened = MeetingStore(directory: directory)
        #expect(reopened.meetings.map(\.app) == ["Meet", "Zoom"])
        #expect(reopened.meetings[1].speakers == ["You", "Priya"])
        reopened.delete(meeting.id)
        #expect(!FileManager.default.fileExists(atPath: reopened.audioFolder(meeting.id).path))
        #expect(MeetingStore(directory: directory).meetings.map(\.app) == ["Meet"])
    }
}
