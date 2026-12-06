import Charts
import Cleaner
import GlideCore
import Learning
import SwiftUI

/// One run of the cleanup model's training. Counts only, never text, so it can sit in UserDefaults.
struct TrainingRun: Codable, Identifiable {
    let start: Date
    let seconds: Double
    /// Nil when the run stopped early because the Mac was needed, or failed. Nothing changed then.
    let report: Cleaner.Report?
    var id: Date { start }
}

/// How the cleanup model tunes itself to you: where and when it trains, on what, and whether each run helped.
struct TrainingView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("learnFromEdits") private var learn = true

    var body: some View {
        let examples = Labeller.cleanupPairs(from: app.store.records).count
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                headline
                facts(examples: examples)
                RunCharts(runs: app.trainingRuns)
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("Runs") {
                        Button(app.isTraining ? "Training…" : "Train Now", action: app.trainNow)
                            .disabled(!learn || app.isTraining || !app.cleanupReady || examples == 0)
                            .help(examples == 0 ? "Training starts after \(Labeller.minimumCorrections) fixes to punctuation, fillers or formatting." : "Runs tonight's training now. It uses the GPU for a few minutes.")
                    }
                    if app.trainingRuns.isEmpty {
                        EmptyNote(examples == 0
                            ? "Training starts after you fix punctuation, fillers or formatting in \(Labeller.minimumCorrections) dictations."
                            : "The first run happens tonight while your Mac is idle.")
                    } else {
                        VStack(spacing: 0) {
                            ForEach(app.trainingRuns) { run in
                                RunRow(run: run)
                                if run.id != app.trainingRuns.last?.id { Divider().padding(.leading, 12) }
                            }
                        }
                        .card(padding: 6)
                    }
                }
            }
            .padding([.horizontal, .bottom], 28).padding(.top, 8)
            .frame(maxWidth: Tokens.contentWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private var headline: some View {
        HStack(spacing: 10) {
            if !learn {
                Text("Training is off")
                Spacer()
                Button("Turn On") { learn = true }.buttonStyle(.borderedProminent)
            } else if app.isTraining {
                Text("Training now")
                ProgressView().controlSize(.small)
                Spacer()
            } else if let last = app.trainingRuns.first {
                Text("Last trained \(last.start, format: .relative(presentation: .named))")
                Spacer()
            } else {
                Text("Not trained yet")
                Spacer()
            }
        }
        .font(.system(size: 24, weight: .semibold, design: .rounded))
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

/// Each finished run's gain, and how much it had to learn from, oldest on the left.
private struct RunCharts: View {
    let runs: [TrainingRun]

    var body: some View {
        let finished = runs.reversed().compactMap { run in run.report.map { (start: run.start, report: $0) } }
        if !finished.isEmpty {
            HStack(alignment: .top, spacing: 28) {
                chart("Gain per run") {
                    Chart(finished, id: \.start) { run in
                        BarMark(x: .value("Run", run.start), y: .value("Gain", run.report.gain), width: 12)
                            .foregroundStyle(run.report.kept ? Tokens.tintGraphic : Color.secondary.opacity(0.35))
                            .cornerRadius(3)
                    }
                    .help("Fewer fixes on dictations it didn't train on")
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 3)) { value in
                            AxisGridLine()
                            AxisValueLabel { if let v = value.as(Double.self) { Text(v, format: .percent.precision(.fractionLength(0))) } }
                        }
                    }
                }
                chart("Examples per run") {
                    Chart(finished, id: \.start) { run in
                        let count = run.report.trained + run.report.heldOut
                        AreaMark(x: .value("Run", run.start), y: .value("Examples", count))
                            .foregroundStyle(Tokens.tintGraphic.opacity(0.12)).interpolationMethod(.monotone)
                        LineMark(x: .value("Run", run.start), y: .value("Examples", count))
                            .foregroundStyle(Tokens.tintGraphic).interpolationMethod(.monotone)
                        PointMark(x: .value("Run", run.start), y: .value("Examples", count))
                            .foregroundStyle(Tokens.tintGraphic).symbolSize(18)
                    }
                    .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
                }
            }
            .card(padding: 18)
        }
    }

    private func chart(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content()
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisValueLabel(format: .dateTime.month().day()) } }
                .chartXScale(range: .plotDimension(padding: 14))
                .frame(height: 140).padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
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
        guard let report = run.report else { return "Stopped early or hit an error, so nothing changed. \(minutes)" }
        return "Trained on \(report.trained), tested on \(report.heldOut). Fixes needed \(report.before) → \(report.after). \(minutes)"
    }
}
