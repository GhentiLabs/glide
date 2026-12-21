import Foundation
import GlideCore
import Observation

/// The people Glide knows by voice, in one JSON file. Readable only by this user and never synced.
@MainActor @Observable
public final class VoiceStore {
    public private(set) var voices: [Voice]
    @ObservationIgnored private let url: URL

    public init(url: URL) {
        self.url = url
        voices = (try? JSONDecoder().decode([Voice].self, from: Data(contentsOf: url))) ?? []
    }

    public nonisolated static var defaultURL: URL { Store.defaultDirectory.appendingPathComponent("Voices.json") }

    /// Adds a voiceprint to the person of that name, known or new. Each one makes them easier to tell next time; the
    /// newest twenty are kept.
    public func learn(_ name: String, _ print: [Float]) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !print.isEmpty else { return }
        if let index = voices.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            guard !voices[index].prints.contains(print) else { return }
            voices[index].prints = (voices[index].prints + [print]).suffix(20)
        } else {
            voices.append(Voice(name: name, prints: [print]))
        }
        save()
    }

    public func forget(_ id: UUID) {
        voices.removeAll { $0.id == id }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(voices).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            assertionFailure("Glide could not save the known voices: \(error)")
        }
    }
}
