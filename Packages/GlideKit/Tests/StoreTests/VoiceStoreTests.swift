import Foundation
import GlideCore
import Testing
@testable import Store

@MainActor @Suite struct VoiceStoreTests {
    @Test func voicesAreLearnedKeptPrivateAndForgotten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Voices.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = VoiceStore(url: url)
        store.learn(" Priya ", [1, 0])
        store.learn("priya", [0, 1])   // the same person, however the name is typed
        store.learn("Priya", [0, 1])   // a print she already has
        store.learn("Sam", [])         // nothing to tell Sam by
        store.learn("  ", [1, 1])
        #expect(store.voices.map(\.name) == ["Priya"])
        #expect(store.voices[0].prints == [[1, 0], [0, 1]])
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)

        let reopened = VoiceStore(url: url)
        #expect(reopened.voices == store.voices)
        reopened.forget(reopened.voices[0].id)
        #expect(VoiceStore(url: url).voices.isEmpty)
    }

    @Test func onlyTheNewestTwentyPrintsAreKept() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Voices.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = VoiceStore(url: url)
        for n in 1...25 { store.learn("Priya", [Float(n)]) }
        #expect(store.voices[0].prints.count == 20)
        #expect(store.voices[0].prints.first == [6])
        #expect(store.voices[0].prints.last == [25])
    }
}
