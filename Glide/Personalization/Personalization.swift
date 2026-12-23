import AppKit
import AudioCapture
import Cleaner
import EditTracker
import GlideCore
import IOKit.ps
import Learning
import Overlay
import Recognizer
import Store
import os

/// One local training run. Counts only, never text, so it can sit in UserDefaults.
struct TrainingRun: Codable, Identifiable {
    let start: Date
    let seconds: Double
    /// Nil when the run stopped early or failed. Nothing changed then.
    let report: TrainingReport?
    /// Why it stopped. Older runs didn't record it.
    var stop: TrainingStop?
    var model: String?
    var id: Date { start }
    var title: String {
        if model == "speech" { return "Speech" }
        return model.flatMap(TernModel.init).map { "Tern " + $0.name } ?? "Cleanup"
    }
}

@MainActor @Observable
final class Personalization {
    private let store: Store
    private let audio: AudioStore
    private let recognizer: SpeechRecognizer
    private let account: Account
    private let bar: BarModel
    private let log = Logger(subsystem: "com.ghentilabs.glide", category: "personalization")
    private(set) var revision = 0
    /// Every training run, newest first, for the Training page. Counts only, never text.
    private(set) var trainingRuns: [TrainingRun] = UserDefaults.standard.data(forKey: "trainingRuns")
        .flatMap { try? JSONDecoder().decode([TrainingRun].self, from: $0) } ?? []
    private(set) var isTraining = false
    @ObservationIgnored private(set) var speechProfile = SpeechProfile()
    @ObservationIgnored private var boostedWords: Set<String> = []
    @ObservationIgnored private var trainingIDs: Set<UUID> = []
    @ObservationIgnored private let trainingChanged = OSAllocatedUnfairLock(initialState: false)
    var styles = UserDefaults.standard.dictionary(forKey: "appStyles") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(styles, forKey: "appStyles") }
    }

    func style(for id: String?) -> WritingStyle {
        id.flatMap { styles[$0] }.flatMap(WritingStyle.init) ?? .natural
    }
    /// Progress during a run or the reason Train Now did nothing.
    private(set) var trainingNote: String?
    /// Lets macOS pick an idle time each day to tune the cleanup model on the user's corrections.
    @ObservationIgnored private let nightly = NSBackgroundActivityScheduler(identifier: "com.ghentilabs.glide.cleanup-learning")

    init(store: Store, audio: AudioStore, recognizer: SpeechRecognizer, account: Account, bar: BarModel) {
        self.store = store
        self.audio = audio
        self.recognizer = recognizer
        self.account = account
        self.bar = bar
        store.onVocabularyChange = { [weak self] in self?.boost($0) }
        speechProfile = audio.loadProfile().flatMap { try? JSONDecoder().decode(SpeechProfile.self, from: $0) } ?? SpeechProfile()
        if speechProfile.isActive { Task { try? await recognizer.prepareSpeaker() } }
        store.onTrainingChange = { [weak self] affected in
            guard let self else { return }
            revision += 1
            if !trainingIDs.isDisjoint(with: affected) { trainingChanged.withLock { $0 = true } }
            forgetSpeech(records: affected)
        }
        boost(store.dictionary)
    }

    /// Check even on Macs that restart Glide daily. Each model has its own three-day cooldown.
    func scheduleLearning(_ run: @escaping @MainActor () async -> Void) {
        nightly.repeats = true
        nightly.interval = 6 * 60 * 60
        nightly.tolerance = 2 * 60 * 60
        nightly.qualityOfService = .utility
        nightly.schedule { done in
            Task { @MainActor in
                await run()
                // Never .deferred: macOS retries that within minutes, and a run it keeps stopping would train from scratch all day.
                done(.finished)
            }
        }
    }

    nonisolated private static var externalPower: Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled, let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSACPowerValue
    }

    func plan(for dictation: Dictation) async -> TrainingPlan {
        let records = store.records
        let speech = dictation.modelProgress == nil ? Labeller.speechPairs(
            from: records, dictionary: store.dictionary, hasAudio: audio.has, isCommonWord: Self.isCommonWord) : []
        guard dictation.cleanupReady else { return TrainingPlan(speech: speech, cleanup: []) }
        let fitting = await dictation.cleaner.actor.fitting(records.map(Labeller.transcript))
        let cleanup = Labeller.cleanupPairs(from: records, isMisspelled: { !Self.isCommonWord($0) }, fits: fitting.contains)
        return TrainingPlan(speech: speech, cleanup: cleanup)
    }

    func train(dictation: Dictation, automatic: Bool = false) async {
        let defaults = UserDefaults.standard
        guard !isTraining, defaults.object(forKey: "learnFromEdits") as? Bool ?? true else { return }
        if automatic && !Self.externalPower { return }
        isTraining = true
        defer { isTraining = false; trainingIDs.removeAll() }
        trainingChanged.withLock { $0 = false }
        trainingNote = nil
        nonisolated(unsafe) let scheduler = nightly
        let stop: @Sendable () -> TrainingStop? = { [trainingChanged] in
            if trainingChanged.withLock({ $0 }) { return .dataChanged }
            guard UserDefaults.standard.object(forKey: "learnFromEdits") as? Bool ?? true else { return .disabled }
            return Cleaner.stopReason(automatic: automatic, externalPower: { Self.externalPower }, shouldDefer: { scheduler.shouldDefer })
        }

        func ready(_ model: String, _ corrections: [String]) -> Bool {
            let known = defaults.stringArray(forKey: "trained.\(model)") ?? []
            let last = trainingRuns.first { $0.model == model && $0.report != nil }?.start
            return TrainingPlan.ready(corrections, previous: known, last: last,
                                      minimumNew: model == "speech" ? Labeller.minimumSpeechCorrections : Labeller.minimumNew,
                                      automatic: automatic)
        }

        func finish(_ model: String, start: Date, corrections: [String], result: Result<TrainingReport, TrainingStop>) {
            trainingIDs.removeAll()
            var run = TrainingRun(start: start, seconds: Date.now.timeIntervalSince(start), report: try? result.get(), model: model)
            if case .failure(let reason) = result { run.stop = reason }
            if let report = run.report {
                defaults.set(corrections, forKey: "trained.\(model)")
                store.markHardToLearn(report.hardToLearn)
            }
            trainingRuns.insert(run, at: 0)
            trainingRuns = Array(trainingRuns.prefix(90))
            if let data = try? JSONEncoder().encode(trainingRuns) { defaults.set(data, forKey: "trainingRuns") }
        }

        let previous = trainingRuns.first?.start
        let generation = revision
        let plan = await plan(for: dictation)
        guard generation == revision else { return trainingNote = "Training data changed. Try again." }
        let voice = plan.speech
        let spoken = voice.filter(\.corrected).map { pair in
            let reviews = pair.fixes.map { $0.reviewed ? "1" : "0" }.joined()
            return String(Labeller.fingerprint(pair.id, target: pair.target + "|" + reviews, model: SpeechRecognizer.modelName))
        }
        if ready("speech", spoken), stop() == nil {
            trainingIDs = Set(voice.map(\.id))
            let start = Date.now
            trainingNote = "Checking speech…"
            do {
                let result = try await recognizer.train(voice, current: speechProfile, samples: { [audio] id in
                    audio.load(id).flatMap { try? Opus.decode($0) }
                }, checkStop: { if let reason = stop() { throw reason } })
                if let reason = stop() { throw reason }
                let report = TrainingReport(trained: result.trained, validation: result.validation)
                if report.kept {
                    try audio.saveProfile(JSONEncoder().encode(result.candidate))
                    speechProfile = result.candidate
                }
                finish("speech", start: start, corrections: spoken, result: .success(report))
            } catch {
                let reason: TrainingStop = switch error {
                case SpeechRecognizer.TrainingError.noSpeaker: .noSpeaker
                case SpeechRecognizer.TrainingError.vocabularyChanged: .dataChanged
                case let reason as TrainingStop: reason
                default: .failed
                }
                finish("speech", start: start, corrections: spoken, result: .failure(reason))
            }
        }
        if dictation.cleanupReady, stop() == nil, revision == generation {
            let model = dictation.cleanupModel
            let pairs = plan.cleanup
            let corrections = pairs.filter(\.corrected).map { String(Labeller.fingerprint($0.id, target: $0.target, model: model.revision)) }
            if ready(model.rawValue, corrections) {
                trainingIDs = Set(pairs.map(\.id))
                let start = Date.now
                trainingNote = "Checking cleanup…"
                let result = await dictation.cleaner.actor.learn(from: pairs, shouldStop: stop)
                finish(model.rawValue, start: start, corrections: corrections, result: result)
            }
        }
        trainingNote = nil
        if !automatic && previous == trainingRuns.first?.start {
            trainingNote = "Training needs corrections and untouched dictations that fit the model, with some of each reserved for testing."
        }
    }

    /// A correction that is removed or reclassified must stop influencing dictation immediately.
    private func forgetSpeech(records: Set<UUID> = [], words: Set<String> = []) {
        let count = speechProfile.count
        speechProfile.remove(records: records)
        speechProfile.forget(words)
        if count != speechProfile.count {
            do { try audio.saveProfile(JSONEncoder().encode(speechProfile)) }
            catch { log.error("Could not update the local speech profile") }
        }
    }

    func deleteLearningData(dictation: Dictation) {
        guard !isTraining else { return }
        store.clearLearningData()
        speechProfile = SpeechProfile()
        audio.removeAll()
        for model in TernModel.allCases { UserDefaults.standard.removeObject(forKey: "trained.\(model.rawValue)") }
        UserDefaults.standard.removeObject(forKey: "trained.speech")
        Task {
            do {
                try await dictation.cleaner.actor.clearAdapters()
                dictation.loadCleanup()
            } catch { trainingNote = "Could not remove all personal models." }
        }
    }

    /// Labels made by older rules are redone, since they decide what trains. Learned words stay as they are.
    func relabel() async {
        for record in store.records where (record.labellerVersion ?? Labeller.version) < Labeller.version { await sort(record.id) }
    }

    /// Labels a saved edit with its recording's help, if it has one. The labels stay as they are when that fails.
    private func sort(_ id: UUID) async {
        guard let record = store.records.first(where: { $0.id == id }), let final = record.finalText, let source = record.finalSource else { return }
        // Its own task, because a new dictation cancels the one that followed this edit.
        let sorting = Task.detached(priority: .utility) { [audio, recognizer] () -> [EditSpan]? in
            let samples = audio.load(id).flatMap { try? Opus.decode($0) }
            let hearing = if let samples { try await recognizer.hear(samples) } else { Hearing?.none }
            let labels = Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: final, hearing: hearing)
            let spans = Labeller.keepingChoices(of: record.diff, in: labels)
            // Saving the same labels again would sync them over those of a Mac that has the recording.
            return hearing == nil && spans == record.diff ? nil : spans
        }
        do {
            guard let spans = try await sorting.value,
                store.records.first(where: { $0.id == id })?.finalText == final  // not edited again meanwhile
            else { return }
            store.setFinal(
                id, text: final, source: source, diff: record.confirmed == true ? spans.map(\.settled) : spans,
                labellerVersion: Labeller.version, skipReason: record.skipReason)
        } catch {
            log.error("couldn't check an edit against its recording: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sorts a saved edit, then learns from it.
    private func learn(fromEdit id: UUID, announce: Bool) async {
        let final = store.records.first { $0.id == id }?.finalText
        await sort(id)
        guard let record = store.records.first(where: { $0.id == id }), record.finalText == final else { return }  // that edit does the rest
        if record.excluded != true { learn(from: id, spans: record.diff, announce: announce) }
        if record.finalSource == .history { vouch(for: id) }
        countReverts(in: id)
        account.share(id)
    }

    func settle(_ id: UUID, _ result: EditTracker.Result, kind: FieldKind) async {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        let final = result.final.map { Labeller.withoutAppended(pasted: record.refinedText, final: $0) }
        let spans = final.map { Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: $0) } ?? []
        store.setFinal(
            id, text: final, source: .field, diff: spans, labellerVersion: Labeller.version, fieldKind: kind,
            skipReason: result.skipReason)
        // An edit made in Glide's history meanwhile outranks this one, and has been learned from.
        guard store.records.first(where: { $0.id == id })?.finalSource != .history else { return }
        await learn(fromEdit: id, announce: true)
        let sorted = store.records.first { $0.id == id }?.diff ?? []
        log.notice("""
            tracked \(kind.rawValue, privacy: .public): \(result.outcome?.rawValue ?? result.skipReason?.rawValue ?? "", privacy: .public), \
            \(sorted.count) spans \(sorted.map { $0.unclear == true ? "unclear" : $0.kind.rawValue }.joined(separator: " "), privacy: .public)
            """)
    }

    /// A boosted word the user changed back counts against it; enough of those pause it (Labeller.doubt).
    private func countReverts(in id: UUID) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        for entryID in Labeller.reverts(of: store.dictionary, in: record) {
            guard var entry = store.dictionary.first(where: { $0.id == entryID }), entry.revertedIn?.contains(id) != true else { continue }
            entry.revertedIn = (entry.revertedIn ?? []) + [id]
            store.upsert(entry)
        }
    }

    /// Training's "Keep Word": boosted again, and its count of changes back starts over.
    func keepWord(_ entry: DictionaryEntry) {
        var entry = entry
        (entry.confirmed, entry.revertedIn) = (true, nil)
        store.upsert(entry)
    }

    /// The user's own fix in history. It replaces what the tracker saw, and takes back words learned from the old version.
    func correct(_ id: UUID, to text: String) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        let labels = Labeller.label(raw: record.rawTranscript, pasted: record.refinedText, final: text)
        let spans = Labeller.keepingChoices(of: record.diff, in: labels)
        store.forgetWords(learnedFrom: id)
        store.setFinal(id, text: text, source: .history, diff: spans, labellerVersion: Labeller.version)
        Task { await learn(fromEdit: id, announce: false) }
    }

    /// "Looks Right": the user agrees with why each part changed, so its misheard words are taught, including ones found
    /// only when older fixes were sorted again.
    func confirm(_ id: UUID) {
        guard let record = store.records.first(where: { $0.id == id }), record.excluded != true else { return }
        store.confirm(id)
        learn(from: id, spans: record.diff.map(\.agreed), announce: false)
        vouch(for: id)
    }

    /// The user picked why one part of a fix changed. It teaches that part's word, or takes it back unless another fix teaches it too.
    func decide(_ id: UUID, change: Int, _ cause: EditSpan.Cause) {
        guard let before = store.records.first(where: { $0.id == id })?.diff, before.indices.contains(change) else { return }
        store.decide(id, change: change, cause)
        if cause != .misheard, before[change].cause == .misheard { takeBack(before[change], from: id) }
        guard let record = store.records.first(where: { $0.id == id }), record.excluded != true else { return }
        learn(from: id, spans: [record.diff[change]], announce: false)
        vouch(for: id)
        account.share(id)
    }

    private func takeBack(_ span: EditSpan, from id: UUID) {
        guard let (word, heard, _) = Labeller.vocabulary(from: [span], isCommonWord: Self.isCommonWord).first,
            var entry = store.dictionary.first(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame })
        else { return }
        let isTaught = { (heard: String?) in
            Labeller.isTaught(word, from: heard, besides: id, in: self.store.records, isCommonWord: Self.isCommonWord)
        }
        // A word learned from a dictation that has since been deleted stays: nothing here says it was wrong.
        let isFromHistory = store.records.contains { $0.id == entry.record }
        if entry.source == .learned, isFromHistory, !isTaught(nil) {
            store.remove(entries: [entry.id])
        } else if !isTaught(heard) {
            entry.heardAs.removeAll { $0.caseInsensitiveCompare(heard) == .orderedSame }
            store.upsert(entry)
        }
    }

    /// The word one part of a fix teaches when it was misheard, or nil when Glide knows it already.
    func word(taughtBy span: EditSpan) -> String? {
        Labeller.vocabulary(from: [span.decided(.misheard)], isCommonWord: Self.isCommonWord).first?.word
    }

    /// Keeps the transcript as the user now says it was, for training.
    private func vouch(for id: UUID) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        let said = Labeller.said(in: record)
        store.setSaid(id, record.diff.contains { $0.cause == .misheard } ? said : nil)
    }

    /// "Not a Correction" keeps the record out of learning and takes back what it taught.
    func setExcluded(_ id: UUID, _ excluded: Bool) {
        store.exclude(id, excluded)
        if excluded {
            store.forgetWords(learnedFrom: id)
            account.unshare(id)
        } else if let record = store.records.first(where: { $0.id == id }) {
            learn(from: id, spans: record.diff, announce: false)
            account.share(id)
        }
    }

    /// Adds the unusual words from misheard spans to the vocabulary, which boosts them from the next dictation on.
    private func learn(from id: UUID, spans: [EditSpan], announce: Bool) {
        var added: [DictionaryEntry] = []
        for (word, heard, chosen) in Labeller.vocabulary(from: spans, isCommonWord: Self.isCommonWord) {
            if var known = store.dictionary.first(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame }) {
                if !known.heardAs.contains(where: { $0.caseInsensitiveCompare(heard) == .orderedSame }) {
                    known.heardAs.append(heard)
                    store.upsert(known)
                }
                continue
            }
            var entry = DictionaryEntry(word: word, heardAs: [heard], source: .learned, record: id)
            if chosen { entry.confirmed = true }  // the user picked it, so there is nothing to doubt
            store.upsert(entry)
            added.append(entry)
        }
        // A doubted word waits on the Training page rather than being announced as learned.
        added.removeAll { Labeller.doubt($0, isCommonWord: Self.isCommonWord) != nil }
        guard announce, let first = added.first else { return }
        let ids = Set(added.map(\.id))
        bar.show(Toast(
            symbol: "sparkles", title: added.count == 1 ? "Learned \(first.word)" : "Learned \(added.count) words",
            message: added.count == 1 ? nil : added.map(\.word).joined(separator: ", "),
            actions: [.init("Undo") { [weak self] in self?.store.remove(entries: ids) }], duration: 6))
    }

    /// Only words without doubts are boosted, and never through an alias too weak to point at them.
    private func boost(_ entries: [DictionaryEntry]) {
        revision += 1
        let entries = entries.filter { Labeller.doubt($0, isCommonWord: Self.isCommonWord) == nil }.map { entry in
            var entry = entry
            entry.heardAs.removeAll(where: Labeller.isWeakAlias)
            return entry
        }
        let active = Set(entries.map { $0.word.lowercased() })
        forgetSpeech(words: boostedWords.subtracting(active))
        boostedWords = active
        Task { [recognizer, log] in
            do { try await recognizer.setVocabulary(entries) } catch {
                log.error("vocabulary boosting unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Lowercase words the spell checker knows are ordinary; names and jargon keep their capital.
    static func isCommonWord(_ word: String) -> Bool {
        if let known = commonWords[word] { return known }
        let common = NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0).location == NSNotFound
        commonWords[word] = common
        return common
    }

    /// Answers the spell checker gave. Asking takes long enough to notice when a page checks every correction.
    private static var commonWords: [String: Bool] = [:]
}
