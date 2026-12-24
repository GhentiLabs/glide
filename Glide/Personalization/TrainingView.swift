import Charts
import GlideCore
import Learning
import SwiftUI

/// Speech-only training and the recordings that determine whether an update is kept.
struct TrainingView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("learnFromEdits") private var learn = true
    @State private var showSchedule = false

    var body: some View {
        let isMisspelled = { !Personalization.isCommonWord($0) }
        let plan = app.personalization.plan
        let waiting = app.store.records.filter { Labeller.doubt($0, isMisspelled: isMisspelled) != nil }.count
            + app.store.dictionary.filter { Labeller.doubt($0, isCommonWord: Personalization.isCommonWord) != nil }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    PageHeading(title: "Training", subtitle: "Improve speech recognition on this Mac.")
                    headline
                }
                facts(plan: plan)
                if !plan.eligible {
                    Text("Training needs at least \(Labeller.minimumSpeechCorrections) recorded speech corrections, including one reserved for testing, and untouched recordings for comparison.")
                        .font(.callout).foregroundStyle(Tokens.muted)
                }
                if waiting > 0 { ReviewCard(count: waiting) }
                RunCharts(runs: app.personalization.speechRuns)
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("Runs") {
                        Button("When Glide trains", systemImage: "info.circle") { showSchedule = true }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tokens.muted)
                            .popover(isPresented: $showSchedule, arrowEdge: .top) {
                                Text("Glide trains on external power after \(Labeller.minimumSpeechCorrections) new speech corrections, at most once every three days. Only corrected words teach the speech profile. Untouched recordings check for regressions.")
                                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 280, alignment: .leading).padding(16)
                            }
                        Button(app.personalization.isTraining ? "Training…" : "Train Now", action: { Task { await app.personalization.train() } })
                            .buttonStyle(GlideButton())
                            .disabled(!learn || app.personalization.isTraining || !plan.eligible || app.dictation.modelProgress != nil)
                            .help("Train your speech profile now, even on battery.")
                    }
                    if let note = app.personalization.trainingNote { Text(note).font(Ghenti.font(12)).foregroundStyle(Tokens.muted) }
                    if app.personalization.speechRuns.isEmpty {
                        EmptyNote("No previous speech training runs.")
                    } else {
                        // Group older stops with no recorded cause.
                        let shown = app.personalization.speechRuns.filter { $0.report != nil || $0.stop != nil || $0.id == app.personalization.speechRuns.first?.id }
                        let stopped = app.personalization.speechRuns.count - shown.count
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
            } else if app.personalization.isTraining {
                Text("Training now")
                ProgressView().controlSize(.small)
            } else if let last = app.personalization.speechRuns.first(where: { $0.report != nil }) {
                Text("Last trained \(last.start, format: .relative(presentation: .named))")
            } else {
                Text("Not trained yet")
            }
        }
        .font(Ghenti.font(13, .medium)).foregroundStyle(Tokens.muted)
        .lineLimit(1)
    }

    private func facts(plan: TrainingPlan) -> some View {
        let finished = app.personalization.speechRuns.filter { $0.report != nil }
        let lastKept = app.personalization.speechRuns.first { $0.report?.kept == true }
        let gain = lastKept?.report.map(\.gain)
        return HStack(spacing: 0) {
            StatTile(title: "Speech", value: plan.corrections.formatted(), unit: "corrections")
            StatTile(title: "Untouched", value: plan.controls.formatted(), unit: "test clips")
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

/// Each finished run's gain, oldest on the left.
private struct RunCharts: View {
    let runs: [TrainingRun]

    var body: some View {
        let finished = runs.reversed().compactMap { run in run.report.map { (start: run.start, report: $0) } }
        if let last = finished.last?.report {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Gain per run").font(.subheadline).foregroundStyle(.secondary)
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
                    .frame(height: 140).padding(.top, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                Divider()
                Text(last.diagnosis).font(.callout).foregroundStyle(.secondary)
            }
            .card(padding: 18)
        }
    }
}

extension TrainingReport {
    var diagnosis: String {
        if let validation, validation.regressions > 0 {
            return "The previous profile stayed in place because a previously untouched recording got worse."
        }
        if let count = validation?.speech?.collateral, count > 0 {
            return "Glide rejected this profile because it lost words on a corrected recording."
        }
        if after == before { return "The candidate tied the current profile on reserved corrections. Nothing changed." }
        if !kept { return "The candidate missed more corrected words. Nothing changed." }
        return "Glide kept this profile. It missed fewer corrected words and passed the regression checks."
    }
}

private struct RunRow: View {
    let run: TrainingRun
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(run.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if let ids = run.report?.validation?.speech?.regressed, !ids.isEmpty {
                    let records = app.store.records.filter { ids.contains($0.id) && app.audio.has($0.id) }
                    if !records.isEmpty {
                        DisclosureGroup("Review recordings (\(records.count))") {
                            ForEach(records) { record in
                                Button(record.time.formatted(), systemImage: app.player.playing == record.id ? "stop.fill" : "play.fill") {
                                    app.player.toggle(record)
                                }.buttonStyle(.borderless)
                            }
                        }.font(.caption)
                    }
                }
            }
            Spacer()
            Text(outcome)
                .font(.caption.weight(.semibold))
                .foregroundStyle(run.report?.kept == true ? AnyShapeStyle(Tokens.tint) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(run.report?.kept == true ? AnyShapeStyle(Tokens.tint.opacity(0.12)) : AnyShapeStyle(.primary.opacity(0.06))))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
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
            let units = check.speech == nil ? "word edits" : "missed words"
            let formatting = check.speech.map { " \($0.formatting) formatting-only changes." } ?? ""
            return "Trained on \(report.trained). Tested on \(check.corrected) corrections, \(check.before) → \(check.after) \(units). "
                + "\(check.regressions) of \(check.untouched) untouched got worse.\(formatting) \(minutes)"
        }
        return "Trained on \(report.trained), tested on \(report.heldOut). Fixes \(report.before) → \(report.after). \(minutes)"
    }
}
