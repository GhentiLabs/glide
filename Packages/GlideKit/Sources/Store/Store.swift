import Foundation
import GlideCore
import Observation

/// History and the vocabulary list, kept as JSON files readable only by this user.
/// shortcut: whole-file rewrites; move to SwiftData or SQLite once history reaches tens of thousands of records.
@MainActor @Observable
public final class Store {
    /// Newest first.
    public private(set) var records: [DictationRecord]
    public private(set) var dictionary: [DictionaryEntry]
    private var saveFailed = false
    /// New names of files that couldn't be read at launch.
    @ObservationIgnored private let unreadable: [String]

    /// What's wrong with the saved files, in words for the UI.
    public var problem: String? {
        if saveFailed { return "Glide couldn't save your latest changes. Check that this Mac has free space." }
        guard !unreadable.isEmpty else { return nil }
        return "Glide couldn't read some of its saved data and started fresh. The old data is kept in Library/Application Support/Glide as \(unreadable.formatted())."
    }

    /// Called after every change to the vocabulary list, so the recognizer boosts the new list.
    @ObservationIgnored public var onVocabularyChange: (([DictionaryEntry]) -> Void)?
    /// Called after records change or go away on this Mac, so sync can send them. Changes from sync don't call it.
    @ObservationIgnored public var onRecordsChange: ((_ changed: [UUID], _ deleted: [UUID]) -> Void)?
    /// Local and synced mutations both invalidate training. Only local ones queue a sync upload.
    @ObservationIgnored public var onTrainingChange: ((Set<UUID>) -> Void)?
    @ObservationIgnored private let recordsURL: URL
    @ObservationIgnored private let dictionaryURL: URL

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        recordsURL = directory.appendingPathComponent("history.json")
        dictionaryURL = directory.appendingPathComponent("dictionary.json")
        let history: (items: [DictationRecord], keptAs: String?) = ListFile.load(recordsURL)
        let words: (items: [DictionaryEntry], keptAs: String?) = ListFile.load(dictionaryURL)
        records = history.items
        dictionary = words.items
        unreadable = [history.keptAs, words.keptAs].compactMap(\.self)
    }

    nonisolated public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Glide", isDirectory: true)
    }

    public func add(_ record: DictationRecord) {
        var record = record
        record.modified = .now
        records.insert(record, at: 0)
        saveHistory([record.id])
    }

    /// What the edit tracker or the history editor settled on. An edit made in history outranks the tracker,
    /// so a mistyped edit in the field can be fixed and can't teach Glide the wrong thing.
    public func setFinal(
        _ id: UUID, text: String?, source: FinalSource, diff: [EditSpan], labellerVersion: Int,
        fieldKind: FieldKind? = nil, skipReason: SkipReason? = nil
    ) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        if source == .field, records[index].finalSource == .history { return }
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if source == .history, text?.isEmpty != false { return }  // an empty edit in history changes nothing
        let changed = text.map { $0 != records[index].refinedText } ?? false
        if records[index].finalText != (changed ? text : nil) {
            records[index].confirmed = nil
            records[index].saidText = nil
            records[index].hardToLearn = nil
        }
        records[index].finalText = changed ? text : nil
        records[index].diff = changed ? diff : []
        records[index].verdict = skipReason != nil ? .skipped : changed ? .edited : .untouched
        records[index].skipReason = skipReason
        records[index].finalSource = text == nil ? nil : source
        records[index].labellerVersion = labellerVersion
        if let fieldKind { records[index].fieldKind = fieldKind }
        records[index].modified = .now
        saveHistory([id])
    }

    /// "Not a Correction": the record stays in history and never trains anything.
    public func exclude(_ id: UUID, _ excluded: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].excluded = excluded ? true : nil
        records[index].modified = .now
        saveHistory([id])
    }

    /// "Looks Right" on a doubted fix: it trains again, and what was unclear in it is settled.
    public func confirm(_ id: UUID) {
        update(id) {
            $0.confirmed = true
            $0.diff = $0.diff.map(\.agreed)
        }
    }

    /// The user picked why one part of a fix changed. Picking for every part settles the whole fix.
    public func decide(_ id: UUID, change: Int, _ cause: EditSpan.Cause) {
        update(id) {
            guard $0.diff.indices.contains(change) else { return }
            $0.diff[change] = $0.diff[change].decided(cause)
            if $0.diff.allSatisfy({ $0.chosen == true }) { $0.confirmed = true }
        }
    }

    public func setSaid(_ id: UUID, _ text: String?) { update(id) { $0.saidText = text } }

    public func markHardToLearn(_ ids: [UUID]) { for id in ids { update(id) { $0.hardToLearn = true } } }

    private func update(_ id: UUID, _ change: (inout DictationRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        records[index].modified = .now
        saveHistory([id])
    }

    public func clearHistory() {
        let ids = records.map(\.id)
        records.removeAll()
        saveHistory([], deleted: ids)
    }

    /// A record from another device: inserted in time order, or replacing this Mac's copy.
    public func applyRemote(_ record: DictationRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            // Older clients omit the recognizer output when syncing an edit.
            var incoming = record
            incoming.recognizerTranscript = records[index].recognizerTranscript ?? record.recognizerTranscript
            records[index] = incoming
        } else {
            records.insert(record, at: records.firstIndex { $0.time < record.time } ?? records.endIndex)
        }
        saveHistory([record.id], remote: true)
    }

    /// Deleted on another device.
    public func removeRemote(_ ids: Set<UUID>) {
        records.removeAll { ids.contains($0.id) }
        saveHistory([], deleted: Array(ids), remote: true)
    }

    private func saveHistory(_ changed: [UUID], deleted: [UUID] = [], remote: Bool = false) {
        save(records, to: recordsURL)
        onTrainingChange?(Set(changed + deleted))
        if !remote { onRecordsChange?(changed, deleted) }
    }

    public func upsert(_ entry: DictionaryEntry) {
        if let index = dictionary.firstIndex(where: { $0.id == entry.id }) {
            dictionary[index] = entry
        } else {
            dictionary.append(entry)
        }
        save(dictionary, to: dictionaryURL)
        onVocabularyChange?(dictionary)
    }

    public func remove(entries ids: Set<UUID>) {
        dictionary.removeAll { ids.contains($0.id) }
        save(dictionary, to: dictionaryURL)
        onVocabularyChange?(dictionary)
    }

    /// Settings' Delete Learning Data: every vocabulary word and every label goes; the history text stays.
    public func clearLearningData() {
        for i in records.indices {
            records[i].diff = []
            records[i].saidText = nil
            records[i].confirmed = nil
            records[i].hardToLearn = nil
            records[i].labellerVersion = nil
        }
        save(records, to: recordsURL)
        onTrainingChange?(Set(records.map(\.id)))
        remove(entries: Set(dictionary.map(\.id)))
    }

    /// Takes back the words learned from one dictation, before it is relabelled or marked as not a correction.
    @discardableResult
    public func forgetWords(learnedFrom record: UUID) -> [DictionaryEntry] {
        let gone = dictionary.filter { $0.source == .learned && $0.record == record }
        if !gone.isEmpty { remove(entries: Set(gone.map(\.id))) }
        return gone
    }

    private func save<T: Encodable>(_ items: [T], to url: URL) {
        let failed = !ListFile.save(items, to: url)
        if saveFailed != failed { saveFailed = failed }
    }
}
