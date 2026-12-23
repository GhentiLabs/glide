import Charts
import Cleaner
import GlideCore
import Learning
import SwiftUI

/// How the cleanup model tunes itself to you: where and when it trains, on what, and whether each run helped.
struct TrainingView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("learnFromEdits") private var learn = true
    @State private var showSchedule = false
    @State private var plan = TrainingPlan(speech: [], cleanup: [])

    var body: some View {
        let isMisspelled = { !Personalization.isCommonWord($0) }
        let speech = plan.speech.filter(\.corrected).count
        let cleanup = plan.cleanup.filter(\.corrected).count
        let waiting = app.store.records.filter { Labeller.doubt($0, isMisspelled: isMisspelled) != nil }.count
            + app.store.dictionary.filter { Labeller.doubt($0, isCommonWord: Personalization.isCommonWord) != nil }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    PageHeading(title: "Training", subtitle: "Personalize dictation on this Mac.")
                    headline
                }
                facts(speech: speech, cleanup: cleanup)
                if speech == 0 || cleanup == 0 {
                    Text("Speech needs \(Labeller.minimumSpeechCorrections) recorded corrections. Cleanup needs \(Labeller.minimumCorrections) corrections, including \(Labeller.minimumHeldOut) for testing. Both need untouched examples.")
                        .font(.callout).foregroundStyle(Tokens.muted)
                }
                if waiting > 0 { ReviewCard(count: waiting) }
                RunCharts(runs: app.personalization.trainingRuns)
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("Runs") {
                        Button("When Glide trains", systemImage: "info.circle") { showSchedule = true }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tokens.muted)
                            .popover(isPresented: $showSchedule, arrowEdge: .top) {
                                Text("Glide checks each model on external power after \(Labeller.minimumSpeechCorrections) new speech corrections or \(Labeller.minimumNew) new cleanup corrections, at most once every three days. It keeps a change only if it reduces errors on reserved corrections without making any untouched test worse.")
                                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 280, alignment: .leading).padding(16)
                            }
                        Button(app.personalization.isTraining ? "Training…" : "Train Now", action: { Task { await app.personalization.train(dictation: app.dictation) } })
                            .buttonStyle(GlideButton())
                            .disabled(!learn || app.personalization.isTraining || ((speech == 0 || app.dictation.modelProgress != nil) && (cleanup == 0 || !app.dictation.cleanupReady)))
                            .help("Train eligible models on this Mac, even on battery.")
                    }
                    if let note = app.personalization.trainingNote { Text(note).font(Ghenti.font(12)).foregroundStyle(Tokens.muted) }
                    if app.personalization.trainingRuns.isEmpty {
                        EmptyNote("No previous training runs.")
                    } else {
                        // Group older stops with no recorded cause.
                        let shown = app.personalization.trainingRuns.filter { $0.report != nil || $0.stop != nil || $0.id == app.personalization.trainingRuns.first?.id }
                        let stopped = app.personalization.trainingRuns.count - shown.count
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
        .task(id: "\(app.personalization.revision)-\(app.dictation.modelProgress == nil)-\(app.dictation.cleanupReady)-\(app.dictation.cleanupModel.rawValue)") {
            let next = await app.personalization.plan(for: app.dictation)
            if !Task.isCancelled { plan = next }
        }
        .onDisappear { app.player.stop() }
    }

    private var headline: some View {
        HStack(spacing: 10) {
            if !learn {
                Text("Training is off")
                Button("Turn On") { learn = true }.buttonStyle(.borderedProminent)
            } else if app.personalization.isTraining {
                Text("Training now")
                ProgressView().controlSize(.small)
            } else if let last = app.personalization.trainingRuns.first(where: { $0.report != nil }) {
                Text("Last trained \(last.start, format: .relative(presentation: .named))")
            } else {
                Text("Not trained yet")
            }
        }
        .font(Ghenti.font(13, .medium)).foregroundStyle(Tokens.muted)
        .lineLimit(1)
    }

    private func facts(speech: Int, cleanup: Int) -> some View {
        let finished = app.personalization.trainingRuns.filter { $0.report != nil }
        let lastKept = app.personalization.trainingRuns.first { $0.report?.kept == true }
        let gain = lastKept?.report.map(\.gain)
        return HStack(spacing: 0) {
            StatTile(title: "Speech", value: speech.formatted(), unit: "corrections")
            StatTile(title: "Tern " + app.dictation.cleanupModel.name, value: cleanup.formatted(), unit: "corrections")
            StatTile(title: "Runs kept", value: finished.filter { $0.report?.kept == true }.count.formatted(),
                     unit: "of \(finished.count)")
            StatTile(title: "Last gain", value: gain.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "–",
                     unit: gain == nil ? "" : "fewer fixes")
        }
        .card(padding: 18)
    }
}

extension TrainingReport {
    /// The share of held-out fixes the new add-on saved; negative when it did worse.
    var gain: Double { before == 0 ? 0 : Double(before - after) / Double(before) }
}

/// How many learned words and corrections wait for the user. Corrections is where they're answered.
private struct ReviewCard: View {
    let count: Int
    @Environment(AppModel.self) private var app
    @AppStorage("mainSection") private var section = MainWindow.Section.training

    var body: some View {
        HStack(spacing: 12) {
            Text(count, format: .number).font(Ghenti.font(20, .medium)).monospacedDigit()
            Text("\(count == 1 ? "correction is" : "corrections are") paused until you check \(count == 1 ? "it" : "them")")
                .font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
            Spacer()
            Button("Check") {
                app.showsCorrections = true
                section = .learned
            }
            .buttonStyle(GlideButton())
        }
        .card(padding: 14)
    }
}

/// A learned word Glide has doubts about: not boosted until the user decides.
struct WordReviewRow: View {
    let entry: DictionaryEntry
    let doubt: Labeller.WordDoubt
    @Environment(AppModel.self) private var app

    /// Where it went wrong if you changed it back, otherwise where it was learned.
    private var record: DictationRecord? { app.store.records.first { $0.id == entry.revertedIn?.last ?? entry.record } }

    private var reason: String {
        switch doubt {
        case .commonWord: "An everyday word, so boosting it can replace words you meant."
        case .weakAlias(let heard): "Learned from “\(heard)”, too little sound to match safely."
        case .changedBack(let times): "You changed it back \(times) times."
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle().fill(Tokens.tint).frame(width: 7, height: 7).frame(width: 16).accessibilityLabel("To check")
            if let record, app.audio.has(record.id) {
                Button("Play", systemImage: app.player.playing == record.id ? "stop.fill" : "play.fill") { app.player.toggle(record) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tokens.tint)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(entry.word).font(Ghenti.font(14, .medium)).foregroundStyle(Tokens.tint)
                    if let heard = entry.heardAs.first { Text("heard as “\(heard)”").foregroundStyle(.secondary) }
                }
                Text(reason).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Forget") { app.store.remove(entries: [entry.id]) }.buttonStyle(.borderless)
            Button("Keep Word") { app.personalization.keepWord(entry) }
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Play Recording") {
            if let record { app.player.toggle(record) }
        }
        .accessibilityAction(named: "Keep Word") { app.personalization.keepWord(entry) }
        .accessibilityAction(named: "Forget") { app.store.remove(entries: [entry.id]) }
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
                if !last.epochLosses.isEmpty {
                    chart("Loss, last run") { LearningCurve(report: last) }
                }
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
    let report: TrainingReport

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

extension TrainingReport {
    /// What the losses say about the run, worst problem first.
    var diagnosis: String {
        if let broken, broken > 0 {
            return "Glide kept the previous model because \(broken) safety examples got worse."
        }
        if let validation {
            if validation.regressions > 0 {
                return "Glide kept the previous model. The candidate made \(validation.regressions) untouched dictations worse."
            }
            if after == before { return "The candidate tied the current model on reserved corrections. Nothing changed." }
            if !kept { return "The candidate made more errors on reserved corrections. Nothing changed." }
            return "Glide kept this change. It saved \(before - after) word edits on reserved corrections and passed the untouched checks."
        }
        // shortcut: fixed thresholds from a handful of runs, retune once there are real nights to look at.
        guard let first = epochLosses.first, let last = epochLosses.last else { return "" }
        if last > first * 0.9 {
            return "Training loss barely fell, so it found no pattern to learn. Your fixes may disagree with each other."
        }
        if heldOutLossAfter >= heldOutLossBefore {
            return "It learned your examples but did worse on dictations it hadn't seen, so it memorized them. More fixes will help."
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
                Text("\(run.title) · \(run.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))")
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
            case .noSpeaker: "Too few recordings matched the main voice"
            case .dataChanged: "The training data changed"
            case .disabled: "Learning was turned off"
            case .failed: "Training hit an error"
            case nil: "Stopped early or hit an error"
            }
            return "\(reason), so nothing changed. \(minutes)"
        }
        if let check = report.validation {
            let safety = report.broken.map { " \($0) safety regressions." } ?? ""
            return "Trained on \(report.trained). Tested on \(check.corrected) corrections, \(check.before) → \(check.after) word edits. "
                + "\(check.regressions) of \(check.untouched) untouched got worse.\(safety) \(minutes)"
        }
        let loss = { (x: Float) in x.formatted(.number.precision(.fractionLength(2))) }
        return "Trained on \(report.trained), tested on \(report.heldOut). Fixes \(report.before) → \(report.after), "
            + "held-out loss \(loss(report.heldOutLossBefore)) → \(loss(report.heldOutLossAfter)). \(minutes)"
    }
}
