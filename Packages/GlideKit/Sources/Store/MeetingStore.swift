import Foundation
import GlideCore
import Observation

/// Recorded calls, one JSON file each, plus the audio of any call not yet transcribed. Readable only by this user and
/// never synced.
@MainActor @Observable
public final class MeetingStore {
    /// Newest first.
    public private(set) var meetings: [Meeting]
    @ObservationIgnored public let directory: URL

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        self.directory = directory
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        meetings = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Meeting.self, from: Data(contentsOf: $0)) }
            .sorted { $0.start > $1.start }
    }

    public nonisolated static var defaultDirectory: URL { Store.defaultDirectory.appendingPathComponent("Meetings", isDirectory: true) }

    /// Where a call's audio is kept until its transcript is made.
    public func audioFolder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    public func save(_ meeting: Meeting) {
        if let index = meetings.firstIndex(where: { $0.id == meeting.id }) { meetings[index] = meeting } else { meetings.insert(meeting, at: 0) }
        let url = directory.appendingPathComponent(meeting.id.uuidString + ".json")
        do {
            try JSONEncoder().encode(meeting).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            assertionFailure("Glide could not save a meeting: \(error)")
        }
    }

    public func rename(_ id: UUID, speaker: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var meeting = meetings.first(where: { $0.id == id }), meeting.speakers.indices.contains(speaker) else { return }
        meeting.speakers[speaker] = name
        save(meeting)
    }

    /// The transcript and any audio still waiting.
    public func delete(_ id: UUID) {
        meetings.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString + ".json"))
        try? FileManager.default.removeItem(at: audioFolder(id))
    }
}
