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
                HowItWorks(sharing: app.account.sharesForTraining)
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
        let lastKept = app.trainingRuns.first { $0.report?.kept == true }
        let gain = lastKept?.report.map { $0.before == 0 ? 0 : Double($0.before - $0.after) / Double($0.before) }
        return HStack(spacing: 0) {
            StatTile(title: "Trains on", value: "This Mac", unit: "")
            StatTile(title: "Your model", value: lastKept == nil ? "Base" : "Tuned",
                     unit: lastKept.map { $0.start.formatted(.dateTime.month().day()) } ?? "")
            StatTile(title: "Examples", value: examples.formatted(), unit: "ready")
            StatTile(title: "Last gain", value: gain.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "–",
                     unit: gain == nil ? "" : "fewer fixes")
        }
        .card(padding: 18)
    }
}

/// The three steps of a night, so the numbers above mean something.
private struct HowItWorks: View {
    let sharing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("How it works")
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 20) {
                    step("pencil.line", "Your fixes",
                         "Dictations where you fixed punctuation, fillers or formatting, plus some you kept as they were. Misheard words go to Learned instead.")
                    step("moon.stars", "Overnight, on this Mac",
                         "Once a day while your Mac is idle, Glide trains a small add-on for its cleanup model on the GPU. It stops if you need the Mac.")
                    step("checkmark.seal", "Kept only if better",
                         "Every fifth example is held back as a test. The add-on stays only if it needs fewer fixes on those than the model you have.")
                }
                Divider()
                Text(sharing
                    ? "Your dictations never leave this Mac for this. You also share copies with Ghenti, which uses them to train Glide's models for everyone."
                    : "Your dictations never leave this Mac for this, and nothing is shared with Ghenti.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .card(padding: 18)
        }
    }

    private func step(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Tokens.tint).frame(height: 22)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
