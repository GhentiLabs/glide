import AppKit
import GlideCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    /// The transcripts being edited. Kept here because a row loses its own state once it scrolls away.
    @State private var drafts: [UUID: String] = [:]

    /// A dictation and where it sits in its day's card.
    private struct Entry: Identifiable {
        let record: DictationRecord
        let startsDay: Bool
        var endsDay = true
        var id: UUID { record.id }
    }

    private var entries: [Entry] {
        let matching = query.isEmpty ? app.store.records : app.store.records.filter { $0.matchesTranscript(query) }
        var result: [Entry] = []
        for record in matching {
            let sameDay = result.last.map { Calendar.current.isDate($0.record.time, inSameDayAs: record.time) } ?? false
            if sameDay { result[result.count - 1].endsDay = false }
            result.append(Entry(record: record, startsDay: !sameDay))
        }
        return result
    }

    var body: some View {
        let entries = entries
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Headline()
                if let problem = app.store.problem {
                    Text(problem).font(Ghenti.font(13)).foregroundStyle(Ghenti.error).textSelection(.enabled)
                }
                if !app.store.records.isEmpty { Stats(records: app.store.records) }
                GettingStarted()
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("History") { SearchPill(query: $query, prompt: "Search dictations") }
                    if app.store.records.isEmpty {
                        EmptyNote("Hold \(app.dictation.shortcuts.dictate.label) in any app and speak. What you say shows up here.")
                    } else if entries.isEmpty {
                        EmptyNote("Nothing matches “\(query)”.")
                    }
                    // One flat lazy list: only the rows in view are built, and a stack per day would jump when scrolling back up.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                if entry.startsDay {
                                    Text(Self.title(for: entry.record.time)).font(Ghenti.font(12, .medium)).foregroundStyle(Tokens.muted)
                                        .padding(.top, entry.id == entries.first?.id ? 0 : 14)
                                }
                                HistoryRow(record: entry.record, draft: $drafts[entry.id])
                                    .overlay(alignment: .bottom) {
                                        if !entry.endsDay { Divider().padding(.leading, 92) }
                                    }
                                    .cardSlice(top: entry.startsDay, bottom: entry.endsDay)
                            }
                        }
                    }
                }
            }
            .pageInsets()
            .frame(maxWidth: Tokens.contentWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }
}

/// "Hold fn to dictate in Messages", or what stands in the way.
private struct Headline: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            if app.dictation.paused {
                Text("Glide is paused")
                Spacer()
                Button("Resume") { app.dictation.paused = false }.buttonStyle(.borderedProminent)
            } else if !app.dictation.hasAccessibility {
                Text("Glide needs Accessibility")
                Spacer()
                Button("Open Settings", action: app.dictation.guideAccessibility).buttonStyle(.borderedProminent)
            } else if let progress = app.dictation.modelProgress, !app.dictation.modelFailed {
                Text(progress < 1 ? "Downloading" : "Getting ready")
                ProgressView(value: progress < 1 ? progress : nil).frame(width: 120)
                if progress < 1 { Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
            } else {
                Text("Hold")
                Text(app.dictation.shortcuts.dictate.label).font(Ghenti.font(20, .medium))
                    .padding(.horizontal, 12).frame(minWidth: 45).frame(height: 39)
                    .background(LinearGradient(colors: [Tokens.tintGraphic.opacity(0.06), Tokens.tintGraphic.opacity(0.24)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
                if let lastApp = app.lastApp, let name = lastApp.localizedName {
                    Text("to dictate in")
                    if let icon = lastApp.icon { Image(nsImage: icon).resizable().frame(width: 25, height: 25) }
                    Text(name)
                } else {
                    Text("to dictate")
                }
                Spacer()
            }
        }
        .font(Ghenti.font(21, .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .animation(Tokens.spring, value: app.lastApp)
    }
}

private struct Stats: View {
    let records: [DictationRecord]

    var body: some View {
        let words = records.reduce(0) { $0 + ($1.finalText ?? $1.refinedText).split(whereSeparator: \.isWhitespace).count }
        // Typing at 40 words a minute against speaking at 150.
        let minutesSaved = Int((Double(words) / 40 - Double(words) / 150).rounded())
        let today = records.filter { Calendar.current.isDateInToday($0.time) }.count
        HStack(spacing: 0) {
            StatTile(title: "Words dictated", value: words.formatted(), unit: "words")
            StatTile(title: "Time saved", value: minutesSaved >= 60 ? "\(minutesSaved / 60) hr \(minutesSaved % 60)" : "\(minutesSaved)", unit: "min")
            StatTile(title: "Today", value: today.formatted(), unit: today == 1 ? "dictation" : "dictations")
        }
        .card(padding: 18)
    }
}

/// A few first tasks that tick themselves off; the row leaves once they're all done.
private struct GettingStarted: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let dictate = app.dictation.shortcuts.dictate.label
        let paste = app.dictation.shortcuts.pasteLast.label
        let tasks: [(symbol: String, title: String, detail: String, done: Bool)] = [
            ("mic", "Your first dictation", "Hold \(dictate) anywhere and speak.", !app.store.records.isEmpty),
            ("hand.tap", "Go hands-free", "Double-tap \(dictate), then tap it again to finish.", app.dictation.usedHandsFree),
            ("clipboard", "Paste the last one", "Press \(paste) to paste your last dictation again.", app.dictation.usedPasteLast),
        ]
        if tasks.contains(where: { !$0.done }) {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Getting started") {
                    Text("\(tasks.filter(\.done).count) of \(tasks.count) complete")
                        .font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
                }
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(tasks, id: \.title) { task in
                            HStack(spacing: 12) {
                                Image(systemName: task.done ? "checkmark.circle.fill" : task.symbol)
                                    .foregroundStyle(task.done ? Tokens.muted : Tokens.tint).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.title).font(Ghenti.font(14, .medium))
                                    Text(task.detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(task.done ? "Done" : "Not done")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ZStack {
                        SoundRibbon().frame(height: 115)
                        HStack(spacing: 5) {
                            if !tasks[0].done || !tasks[1].done {
                                Keycap(dictate, size: 23)
                                if tasks[0].done { Keycap(dictate, size: 23) }
                            } else {
                                Keycap(paste, size: 21)
                            }
                        }
                        .padding(12).background(Tokens.cardFill, in: RoundedRectangle(cornerRadius: 16))
                        .shadow(color: .black.opacity(0.1), radius: 10, y: 5).rotationEffect(.degrees(-6))
                    }
                    .frame(maxWidth: 185).accessibilityHidden(true)
                }
                .padding(20).background(Tokens.well, in: RoundedRectangle(cornerRadius: 18))
            }
            .transition(.opacity)
        }
    }
}

private struct HistoryRow: View {
    let record: DictationRecord
    /// The text being edited; nil when the row is just showing.
    @Binding var draft: String?
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    @State private var copied = false
    @FocusState private var editing: Bool

    private var text: String { record.finalText ?? record.refinedText }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(record.time, format: .dateTime.hour().minute())
                .font(Ghenti.font(12)).monospacedDigit().foregroundStyle(Tokens.muted).fixedSize().frame(width: 64, alignment: .leading)
            Group {
                if let app = InstalledApp.find(record.app) {
                    Image(nsImage: app.icon).resizable().frame(width: 16, height: 16).help(app.name).accessibilityLabel(app.name)
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }
            }
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            if draft != nil {
                editor
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(EditMarks.text(for: record)).lineSpacing(3).textSelection(.enabled)
                    if record.finalText != nil {
                        Text(record.diff.isEmpty ? "edited" : EditMarks.summary(for: record))
                            .font(Ghenti.font(12)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    TranscriptStagesButton(record: record)
                    Button("Edit", systemImage: "pencil") {
                        draft = text
                        editing = true
                    }
                    .help("Edit this transcript")
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
                        .contentTransition(.symbolEffect(.replace))
                        .help("Copy")
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .opacity(hovering || copied ? 1 : 0)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 9).fill(.quaternary.opacity(hovering && draft == nil ? 0.35 : 0)))
        .onHover { hovering = $0 }
    }

    /// Return saves, Escape cancels.
    @ViewBuilder private var editor: some View {
        TextField("Transcript", text: Binding(get: { draft ?? "" }, set: { draft = $0 }), axis: .vertical)
            .textFieldStyle(.plain)
            .focused($editing)
            .onSubmit(save)
            .onExitCommand { draft = nil }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Tokens.tint, lineWidth: 1.5))
            .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 6) {
            Button("Cancel") { draft = nil }
            Button("Save", action: save).buttonStyle(.borderedProminent)
                .disabled((draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .controlSize(.small)
    }

    private func save() {
        if let draft { model.personalization.correct(record.id, to: draft) }
        draft = nil
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}

extension View {
    /// One row of a card shared by several: the whole card, cut off where the next row carries on.
    fileprivate func cardSlice(top: Bool, bottom: Bool) -> some View {
        padding(.horizontal, 6).padding(.top, top ? 6 : 0).padding(.bottom, bottom ? 6 : 0)
            .background {
                Color.clear.card(padding: 0)
                    .padding(.top, top ? 0 : -Tokens.cardRadius).padding(.bottom, bottom ? 0 : -Tokens.cardRadius)
            }
            .clipped()
    }
}
