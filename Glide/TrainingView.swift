import Charts
import Cleaner
import GlideCore
import Learning
import SwiftUI

/// One run of the cleanup model's training. Counts only, never text, so it can sit in UserDefaults.
struct TrainingRun: Codable, Identifiable {
    let start: Date
    let seconds: Double
    /// Nil when the run stopped early or failed. Nothing changed then.
    let report: Cleaner.Report?
    /// Why it stopped. Older runs didn't record it.
    var stop: Cleaner.Stop?
    var id: Date { start }
}

/// How the cleanup model tunes itself to you: where and when it trains, on what, and whether each run helped.
struct TrainingView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("learnFromEdits") private var learn = true
    @State private var showSchedule = false

    var body: some View {
        let isMisspelled = { !AppModel.isCommonWord($0) }
        let examples = Labeller.cleanupPairs(from: app.store.records, isMisspelled: isMisspelled).count
        let flagged = app.store.records.compactMap { record in Labeller.doubt(record, isMisspelled: isMisspelled).map { (record, $0) } }
        let words = app.store.dictionary.compactMap { entry in Labeller.doubt(entry, isCommonWord: AppModel.isCommonWord).map { (entry, $0) } }
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    PageHeading(title: "Training", subtitle: "Personalize dictation on this Mac.")
                    headline
                }
                facts(examples: examples)
                if !flagged.isEmpty || !words.isEmpty { ReviewSection(words: words, flagged: flagged) }
                RunCharts(runs: app.trainingRuns)
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("Runs") {
                        if let note = app.trainingNote { Text(note).font(Ghenti.font(12)).foregroundStyle(Tokens.muted) }
                        Button("When Glide trains", systemImage: "info.circle") { showSchedule = true }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tokens.muted)
                            .popover(isPresented: $showSchedule, arrowEdge: .top) {
                                Text("Glide trains by itself on external power after \(Labeller.minimumNew) new corrections, at most once every three days. It keeps a run only if your fixes improve and nothing else gets worse.")
                                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 260, alignment: .leading).padding(16)
                            }
                        Button(app.isTraining ? "Training…" : "Train Now", action: app.trainNow)
                            .buttonStyle(GlideButton())
                            .disabled(!learn || app.isTraining || !app.cleanupReady || examples == 0)
                            .help(examples == 0 ? "Training needs at least \(Labeller.minimumCorrections) fixes to punctuation, fillers or formatting." : "Starts training even on battery. It uses the GPU for a few minutes.")
                    }
                    if app.trainingRuns.isEmpty {
                        EmptyNote(examples == 0
                            ? "Training starts after you fix punctuation, fillers or formatting in at least \(Labeller.minimumCorrections) dictations."
                            : "Automatic training waits for idle time on external power.")
                    } else {
                        // Only the newest run is worth a row when it stopped; older ones share a line.
                        let shown = app.trainingRuns.filter { $0.report != nil || $0.id == app.trainingRuns.first?.id }
                        let stopped = app.trainingRuns.count - shown.count
                        VStack(spacing: 0) {
                            ForEach(shown) { run in
                                RunRow(run: run)
                                if run.id != shown.last?.id || stopped > 0 { Divider().padding(.leading, 12) }
                            }
                            if stopped > 0 {
                                Text("\(stopped) earlier \(stopped == 1 ? "run" : "runs") stopped early")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 10)
                            }
                        }
                        .card(padding: 6)
                    }
                }
            }
            .pageInsets()
            .frame(maxWidth: Tokens.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .onDisappear { app.player.stop() }
    }

    private var headline: some View {
        HStack(spacing: 10) {
            if !learn {
                Text("Training is off")
                Button("Turn On") { learn = true }.buttonStyle(.borderedProminent)
            } else if app.isTraining {
                Text("Training now")
                ProgressView().controlSize(.small)
            } else if let last = app.trainingRuns.first(where: { $0.report != nil }) {
                Text("Last trained \(last.start, format: .relative(presentation: .named))")
            } else {
                Text("Not trained yet")
            }
        }
        .font(Ghenti.font(13, .medium)).foregroundStyle(Tokens.muted)
        .lineLimit(1)
    }

    private func facts(examples: Int) -> some View {
        let finished = app.trainingRuns.filter { $0.report != nil }
        let lastKept = app.trainingRuns.first { $0.report?.kept == true }
        let gain = lastKept?.report.map(\.gain)
        return HStack(spacing: 0) {
            StatTile(title: "Your model", value: lastKept == nil ? "Base" : "Tuned",
                     unit: lastKept.map { $0.start.formatted(.dateTime.month().day()) } ?? "")
            StatTile(title: "Examples", value: examples.formatted(), unit: "ready")
            StatTile(title: "Runs kept", value: finished.filter { $0.report?.kept == true }.count.formatted(),
                     unit: "of \(finished.count)")
            StatTile(title: "Last gain", value: gain.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "–",
                     unit: gain == nil ? "" : "fewer fixes")
        }
        .card(padding: 18)
    }
}

extension Cleaner.Report {
    /// The share of held-out fixes the new add-on saved; negative when it did worse.
    var gain: Double { before == 0 ? 0 : Double(before - after) / Double(before) }
}

/// Learned words and fixes Glide has doubts about: not boosted, and kept out of training, until the user decides.
private struct ReviewSection: View {
    let words: [(entry: DictionaryEntry, doubt: Labeller.WordDoubt)]
    let flagged: [(record: DictationRecord, doubt: Labeller.Doubt)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Check these") {
                Text("Paused until you decide").font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(words, id: \.entry.id) { item in
                    WordReviewRow(entry: item.entry, doubt: item.doubt)
                    if item.entry.id != words.last?.entry.id || !flagged.isEmpty { Divider().padding(.leading, 12) }
                }
                ForEach(flagged, id: \.record.id) { item in
                    ReviewRow(record: item.record, doubt: item.doubt)
                    if item.record.id != flagged.last?.record.id { Divider().padding(.leading, 12) }
                }
            }
            .card(padding: 6)
        }
    }
}

private struct WordReviewRow: View {
    let entry: DictionaryEntry
    let doubt: Labeller.WordDoubt
    @Environment(AppModel.self) private var app

    private var reason: String {
        switch doubt {
        case .commonWord: "An everyday word, so boosting it can replace words you meant."
        case .weakAlias(let heard): "Learned from “\(heard)”, too little sound to match safely."
        case .changedBack(let times): "You changed it back \(times) times."
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            // Where it went wrong if you changed it back, otherwise where it was learned.
            PlayButton(id: entry.revertedIn?.last ?? entry.record)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(entry.word).font(.body.weight(.semibold)).foregroundStyle(Tokens.tint)
                    if let heard = entry.heardAs.first { Text("heard as “\(heard)”").foregroundStyle(.secondary) }
                }
                Label { Text(reason) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tokens.tint) }
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Forget") { app.store.remove(entries: [entry.id]) }.buttonStyle(.borderless)
            Button("Keep Word") { app.keepWord(entry) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Play Recording") {
            if let id = entry.revertedIn?.last ?? entry.record { app.player.toggle(id, from: app.audio) }
        }
        .accessibilityAction(named: "Keep Word") { app.keepWord(entry) }
        .accessibilityAction(named: "Forget") { app.store.remove(entries: [entry.id]) }
    }
}

private struct ReviewRow: View {
    let record: DictationRecord
    let doubt: Labeller.Doubt
    @Environment(AppModel.self) private var app

    private var reason: String {
        switch doubt {
        case .misspelled(let word): "“\(word)” isn't a word. A typo, or Glide read the field before you finished."
        case .mostlyChanged: "Most of it changed, so Glide may have read the wrong text."
        case .hardToLearn: "Training couldn't learn this. It may disagree with your other fixes."
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            PlayButton(id: record.id)
            VStack(alignment: .leading, spacing: 6) {
                Text(EditMarks.text(for: record)).textSelection(.enabled)
                Label { Text(reason) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tokens.tint) }
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Not a Fix") { app.setExcluded(record.id, true) }.buttonStyle(.borderless)
            Button("Looks Right") { app.store.confirm(record.id) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Play Recording") { app.player.toggle(record.id, from: app.audio) }
        .accessibilityAction(named: "Looks Right") { app.store.confirm(record.id) }
        .accessibilityAction(named: "Not a Fix") { app.setExcluded(record.id, true) }
    }
}

/// Plays the dictation's recording, or stops it. Takes the same room when there's no recording, so rows stay aligned.
private struct PlayButton: View {
    let id: UUID?
    @Environment(AppModel.self) private var app

    var body: some View {
        let playing = id != nil && app.player.playing == id
        Group {
            if let id, app.audio.has(id) {
                Button(playing ? "Stop" : "Play Recording", systemImage: playing ? "stop.fill" : "play.fill") {
                    app.player.toggle(id, from: app.audio)
                }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tokens.tint)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Tokens.tint.opacity(0.12)))
                .contentTransition(.symbolEffect(.replace))
                .help(playing ? "Stop" : "Hear what you said")
            } else {
                Image(systemName: "speaker.slash").foregroundStyle(.tertiary).frame(width: 30, height: 30)
                    .help("No recording kept for this dictation")
            }
        }
    }
}

/// Each finished run's gain, and how much it had to learn from, oldest on the left.
private struct RunCharts: View {
    let runs: [TrainingRun]

    var body: some View {
        let finished = runs.reversed().compactMap { run in run.report.map { (start: run.start, report: $0) } }
        if let last = finished.last?.report {
            VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 28) {
                chart("Gain per run") {
                    Chart(finished, id: \.start) { run in
                        BarMark(x: .value("Run", run.start), y: .value("Gain", run.report.gain), width: 12)
                            .foregroundStyle(run.report.kept ? Tokens.tintGraphic : Color.secondary.opacity(0.35))
                            .cornerRadius(3)
                    }
                    .help("Fewer fixes on dictations it didn't train on")
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisValueLabel(format: .dateTime.month().day()) } }
                    .chartXScale(range: .plotDimension(padding: 14))
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 3)) { value in
                            AxisGridLine()
                            AxisValueLabel { if let v = value.as(Double.self) { Text(v, format: .percent.precision(.fractionLength(0))) } }
                        }
                    }
                }
                chart("Loss, last run") { LearningCurve(report: last) }
            }
            Divider()
            Text(last.diagnosis).font(.callout).foregroundStyle(.secondary)
            }
            .card(padding: 18)
        }
    }

    private func chart(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content().frame(height: 140).padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Training loss by epoch, and the held-out loss before and after. Both falling is a run that worked.
private struct LearningCurve: View {
    let report: Cleaner.Report

    private struct Point: Identifiable {
        let series: String
        let epoch: Int
        let loss: Float
        var id: String { "\(series)\(epoch)" }
    }

    var body: some View {
        let training = report.epochLosses.enumerated().map { Point(series: "Training", epoch: $0.offset + 1, loss: $0.element) }
        let heldOut = [Point(series: "Held out", epoch: 0, loss: report.heldOutLossBefore),
                       Point(series: "Held out", epoch: report.epochLosses.count, loss: report.heldOutLossAfter)]
        Chart(training + heldOut) { point in
            LineMark(x: .value("Epoch", point.epoch), y: .value("Loss", point.loss))
                .foregroundStyle(by: .value("Series", point.series))
                .lineStyle(point.series == "Held out" ? StrokeStyle(lineWidth: 2, dash: [4, 3]) : StrokeStyle(lineWidth: 2))
            PointMark(x: .value("Epoch", point.epoch), y: .value("Loss", point.loss))
                .foregroundStyle(by: .value("Series", point.series)).symbolSize(18)
        }
        .chartForegroundStyleScale(["Training": Tokens.tintGraphic, "Held out": Color.secondary])
        .chartXAxis { AxisMarks(values: Array(0...report.epochLosses.count)) { AxisValueLabel(centered: false) } }
        .chartXScale(domain: 0...report.epochLosses.count, range: .plotDimension(padding: 8))
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxisLabel("Epoch", alignment: .center)
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .chartLegend(position: .top, alignment: .trailing)
        .help("Training is loss on the examples it learned from. Held out is loss on dictations it never saw, before and after.")
    }
}

extension Cleaner.Report {
    /// What the losses say about the run, worst problem first.
    var diagnosis: String {
        // shortcut: fixed thresholds from a handful of runs, retune once there are real nights to look at.
        guard let first = epochLosses.first, let last = epochLosses.last else { return "" }
        if last > first * 0.9 {
            return "Training loss barely fell, so it found no pattern to learn. Your fixes may disagree with each other."
        }
        if heldOutLossAfter >= heldOutLossBefore {
            return "It learned your examples but did worse on dictations it hadn't seen, so it memorized them. More fixes will help."
        }
        if let broken, broken > 0 {
            return "It made \(broken) \(broken == 1 ? "dictation" : "dictations") worse that \(broken == 1 ? "was" : "were") fine before, so it wasn't kept."
        }
        if !kept {
            return "It got closer on dictations it hadn't seen, but not enough yet to change what it writes."
        }
        return "It learned your fixes and they carried over to dictations it hadn't seen."
    }
}

private struct RunRow: View {
    let run: TrainingRun

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(run.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(outcome)
                .font(.caption.weight(.semibold))
                .foregroundStyle(run.report?.kept == true ? AnyShapeStyle(Tokens.tint) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(run.report?.kept == true ? AnyShapeStyle(Tokens.tint.opacity(0.12)) : AnyShapeStyle(.primary.opacity(0.06))))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var outcome: String {
        guard let report = run.report else { return "Stopped" }
        return report.kept ? "Kept" : "Not kept"
    }

    private var detail: String {
        let minutes = Duration.seconds(run.seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
        guard let report = run.report else {
            let reason = switch run.stop {
            case .unplugged: "The Mac left external power"
            case .macNeeded: "macOS needed the Mac"
            case .failed: "Training hit an error"
            case nil: "Stopped early or hit an error"
            }
            return "\(reason), so nothing changed. \(minutes)"
        }
        let loss = { (x: Float) in x.formatted(.number.precision(.fractionLength(2))) }
        return "Trained on \(report.trained), tested on \(report.heldOut). Fixes \(report.before) → \(report.after), "
            + "held-out loss \(loss(report.heldOutLossBefore)) → \(loss(report.heldOutLossAfter)). \(minutes)"
    }
}
