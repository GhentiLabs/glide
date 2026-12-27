import Foundation
import CryptoKit
import GlideCore
import Testing
@testable import Store

@MainActor @Suite struct StoreTests {
    @Test func onlyExpiredUncorrectedRecordingsArePruned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = AudioStore(directory: folder, key: SymmetricKey(size: .bits256))
        let old = DictationRecord(time: .distantPast, app: nil, rawTranscript: "yes", refinedText: "Yes.", verdict: .untouched)
        let fixed = DictationRecord(time: .distantPast, app: nil, rawTranscript: "yes", refinedText: "Yes.", verdict: .edited)
        let recent = DictationRecord(app: nil, rawTranscript: "no", refinedText: "No.", verdict: .untouched)
        let records = [old, fixed, recent]
        for record in records { try audio.save(Data([1]), for: record.id) }
        audio.prune(records)
        #expect(!audio.has(old.id))
        #expect(audio.load(fixed.id) == Data([1]))
        #expect(audio.load(recent.id) == Data([1]))
    }

    @Test func remoteChangesInvalidateTrainingWithoutEchoingToSync() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(directory: dir)
        var local: [UUID] = [], invalidated: [Set<UUID>] = []
        store.onRecordsChange = { local += $0 + $1 }
        store.onTrainingChange = { invalidated.append($0) }
        var record = DictationRecord(app: nil, rawTranscript: "call home", refinedText: "Call home.")
        store.add(record)
        record.excluded = true
        store.applyRemote(record)
        store.removeRemote([record.id])
        #expect(local == [record.id])
        #expect(invalidated == [[record.id], [record.id], [record.id]])
        #expect(store.records.isEmpty)
    }

    @Test func acousticProfileIsPrivateAndRemovedWithRecordings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = AudioStore(directory: folder, key: SymmetricKey(size: .bits256))
        let profile = Data("Personal words".utf8)
        try audio.saveProfile(profile)
        #expect(audio.loadProfile() == profile)
        #expect(AudioStore(directory: folder, key: SymmetricKey(size: .bits256)).loadProfile() == nil)
        // Clearing history takes every recording, also one whose dictation is long gone.
        let orphan = UUID()
        try audio.save(Data([1]), for: orphan)
        audio.removeRecordings()
        #expect(!audio.has(orphan) && audio.loadProfile() == profile)
        audio.removeAll()
        #expect(audio.loadProfile() == nil)
    }

    @Test func aFileThatCannotBeReadIsKeptAndSaveErrorsShow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Store(directory: dir).problem == nil)  // nothing saved yet is not a problem
        let damaged = ["history": Data(#"[{"id":"cut off"#.utf8), "dictionary": Data("{}".utf8), "Voices": Data("[1]".utf8)]
        for (name, data) in damaged { try data.write(to: dir.appendingPathComponent("\(name).json")) }

        let store = Store(directory: dir)
        store.add(DictationRecord(app: nil, rawTranscript: "new", refinedText: "New."))
        store.upsert(DictionaryEntry(word: "kubectl"))
        VoiceStore(url: dir.appendingPathComponent("Voices.json")).learn("Ada", [1])
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        for (name, data) in damaged {
            let kept = try #require(files.first { $0.lastPathComponent.hasPrefix("\(name)-unreadable-") })
            #expect(try Data(contentsOf: kept) == data)
        }
        #expect(store.problem?.contains("history-unreadable-") == true)
        #expect(Store(directory: dir).records.map(\.rawTranscript) == ["new"] && Store(directory: dir).problem == nil)

        try FileManager.default.removeItem(at: dir)
        store.add(DictationRecord(app: nil, rawTranscript: "lost", refinedText: "Lost."))
        #expect(store.problem?.contains("couldn't save") == true)
    }

    @Test func survivesRelaunchAndKeepsNewestFirst() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(directory: dir)
        store.add(DictationRecord(app: "com.apple.TextEdit", rawTranscript: "one", refinedText: "One."))
        store.add(DictationRecord(app: nil, rawTranscript: "two", refinedText: "Two."))
        let word = DictionaryEntry(word: "kubectl", heardAs: ["cube control"])
        store.upsert(word)

        let reopened = Store(directory: dir)
        #expect(reopened.records.map(\.rawTranscript) == ["two", "one"])
        #expect(reopened.dictionary.first?.heardAs == ["cube control"])
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("history.json").path)[.posixPermissions]
        #expect(mode as? Int == 0o600)

        reopened.remove(entries: [word.id])
        reopened.clearHistory()
        #expect(Store(directory: dir).records.isEmpty && Store(directory: dir).dictionary.isEmpty)
    }

    @Test func recognitionSurvivesEditsAlongsideLegacyHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacy = #"[{"id":"3A8E3CA1-5737-4095-918A-1486AA7FA90D","time":0,"rawTranscript":"old","refinedText":"Old.","diff":[],"verdict":"untouched"}]"#
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("history.json"))
        let store = Store(directory: dir)
        let original = "  um try Quinn models\n"
        let record = DictationRecord(app: nil, recognizerTranscript: original, rawTranscript: "um try Qwen models",
                                     refinedText: "Try Qwen models.")
        store.add(record)
        store.setFinal(record.id, text: "Try another model.", source: .history, diff: [], labellerVersion: 1)
        let history = Store(directory: dir).records
        #expect(history.count == 2)
        let saved = try #require(history.first)
        #expect(saved.recognizerTranscript == original)
        #expect(saved.rawTranscript == "um try Qwen models")
        #expect(saved.refinedText == "Try Qwen models.")
        #expect(saved.finalText == "Try another model.")
        #expect(["quinn", "um try Qwen", "models.", "another"].allSatisfy(saved.matchesTranscript))
        #expect(!saved.matchesTranscript("unrelated"))
        #expect(history.last?.recognizerTranscript == nil && history.last?.rawTranscript == "old")

        let olderClient = DictationRecord(id: record.id, time: record.time, app: nil, rawTranscript: record.rawTranscript,
                                          refinedText: record.refinedText, finalText: "Try a new version.", verdict: .edited)
        store.applyRemote(olderClient)
        let updated = try #require(Store(directory: dir).records.first)
        #expect(updated.finalText == olderClient.finalText)
        #expect(updated.recognizerTranscript == original)
    }

    @Test func correctionReplacesTheFinalTextAndSurvivesRelaunch() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        let record = DictationRecord(
            app: nil, rawTranscript: "see you thursday", refinedText: "See you Thursday.", finalText: "See you Thurdsay.",
            diff: [EditSpan(pastedWords: 2..<3, finalWords: 2..<3, before: "Thursday.", after: "Thurdsay.", kind: .misheard)],
            verdict: .edited)
        store.add(record)

        let fix = [EditSpan(pastedWords: 2..<2, finalWords: 2..<3, before: "", after: "on", kind: .addition)]
        store.setFinal(record.id, text: "  See you on Thursday.\n", source: .history, diff: fix, labellerVersion: 1)
        let reloaded = Store(directory: directory).records[0]
        #expect(reloaded.finalText == "See you on Thursday.")
        #expect(reloaded.verdict == .edited)
        #expect(reloaded.diff == fix)  // the mistyped span must not outlive the correction
        #expect(reloaded.finalSource == .history)

        // A late result from the field tracker can't overwrite what the user set in history.
        store.setFinal(record.id, text: "See you Thurdsay.", source: .field, diff: [], labellerVersion: 1)
        #expect(store.records[0].finalText == "See you on Thursday.")

        store.setFinal(record.id, text: "See you Thursday.", source: .history, diff: [], labellerVersion: 1)
        #expect(store.records[0].finalText == nil)
        #expect(store.records[0].verdict == .untouched)

        store.setFinal(record.id, text: "   ", source: .history, diff: [], labellerVersion: 1)
        #expect(store.records[0].verdict == .untouched)  // an empty edit changes nothing
    }

    @Test func answeringForEveryChangeSettlesAFixAndSurvivesRelaunch() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        var name = EditSpan(pastedWords: 2..<3, finalWords: 2..<3, before: "Marta", after: "Mirotto", kind: .misheard)
        name.unclear = true
        let record = DictationRecord(
            app: nil, rawTranscript: "Send Marta slides", refinedText: "Send it Marta big slides", finalText: "Send it Mirotto large slides",
            diff: [name, EditSpan(pastedWords: 3..<4, finalWords: 3..<4, before: "big", after: "large", kind: .rewrite)], verdict: .edited)
        store.add(record)

        store.decide(record.id, change: 0, .mine)
        #expect(store.records[0].diff.map(\.cause) == [.mine, .mine] && store.records[0].confirmed == nil)
        store.decide(record.id, change: 1, .cleanup)
        store.decide(record.id, change: 7, .cleanup)  // a change that isn't there
        let reloaded = Store(directory: directory).records[0]
        #expect(reloaded.diff.map(\.cause) == [.mine, .cleanup] && reloaded.confirmed == true)
    }

    @Test func forgettingARecordRemovesOnlyItsLearnedWords() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        let record = UUID()
        store.upsert(DictionaryEntry(word: "Kubernetes", source: .learned, record: record))
        store.upsert(DictionaryEntry(word: "Grafana", source: .learned, record: UUID()))
        store.upsert(DictionaryEntry(word: "Ghenti", source: .user, record: record))
        #expect(store.forgetWords(learnedFrom: record).map(\.word) == ["Kubernetes"])
        #expect(store.dictionary.map(\.word) == ["Grafana", "Ghenti"])
    }
}
