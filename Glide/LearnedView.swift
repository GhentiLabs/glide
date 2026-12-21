import AppKit
import Charts
import GlideCore
import SwiftUI

/// What Glide picked up from your fixes, from the result down to the evidence.
struct LearnedView: View {
    @Environment(AppModel.self) private var app

    @State private var fixes = false
    @State private var query = ""
    @State private var adding = false
    @State private var draft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    PageHeading(title: "Dictionary", subtitle: "Names, terms and corrections Glide learns from you.")
                    Button("Add word", systemImage: "plus") { adding = true }.buttonStyle(GlideButton())
                }
                HStack {
                    PageTabs(first: "Words", second: "Corrections", showSecond: $fixes)
                    Spacer()
                    if !fixes { SearchPill(query: $query, prompt: "Search dictionary") }
                }
                if fixes {
                    EditRate(records: app.store.records)
                    FixesSection()
                    AppsSection(records: app.store.records)
                } else {
                    dictionary
                }
            }
            .pageInsets().frame(maxWidth: Tokens.contentWidth).frame(maxWidth: .infinity)
        }
        .alert("Add a word", isPresented: $adding) {
            TextField("Name or term", text: $draft)
            Button("Cancel", role: .cancel) { draft = "" }
            Button("Add") {
                let word = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !word.isEmpty else { return }
                app.store.upsert(DictionaryEntry(word: word))
                draft = ""
                query = ""
                fixes = false
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private var dictionary: some View {
        let words = app.store.dictionary.filter { query.isEmpty || $0.word.localizedCaseInsensitiveContains(query) }
            .sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Teach Glide a name").font(Ghenti.font(15, .medium))
                Text("Add a term here or correct it where you dictate. Glide listens for it next time.")
                    .font(Ghenti.font(13)).foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 5) {
                example("pie torch", "PyTorch").rotationEffect(.degrees(-5)).offset(x: -9)
                example("see addle", "Seattle").rotationEffect(.degrees(4)).offset(x: 7)
            }.frame(width: 170)
        }
        .padding(22)
        .background(alignment: .trailing) { SoundRibbon().frame(width: 240) }
        .background(Tokens.well, in: RoundedRectangle(cornerRadius: Tokens.cardRadius))
        if words.isEmpty {
            EmptyNote(query.isEmpty ? "Your saved words will appear here." : "No matching words.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: 12)], spacing: 10) {
                ForEach(words) { WordChip(entry: $0) }
            }
        }
    }

    private func example(_ heard: String, _ term: String) -> some View {
        HStack {
            Text(heard).strikethrough().foregroundStyle(Tokens.muted)
            Image(systemName: "arrow.right").foregroundStyle(Tokens.tint)
            Text(term)
        }
        .font(Ghenti.font(12, .medium)).padding(.horizontal, 13).padding(.vertical, 8)
        .background(Tokens.cardFill, in: RoundedRectangle(cornerRadius: 9))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
    }
}

/// The share of followed dictations you fixed, by week. Falling is good.
private struct EditRate: View {
    let records: [DictationRecord]

    private struct Week: Identifiable {
        let start: Date
        let followed: Int
        let edited: Int
        var id: Date { start }
        var rate: Double { followed == 0 ? 0 : Double(edited) / Double(followed) }
    }

    private var weeks: [Week] {
        let calendar = Calendar.current
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now
        return (0..<8).reversed().compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek),
                let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start)
            else { return nil }
            let inWeek = records.filter { $0.time >= start && $0.time < end && ($0.verdict == .edited || $0.verdict == .untouched) }
            return Week(start: start, followed: inWeek.count, edited: inWeek.filter { $0.verdict == .edited }.count)
        }
    }

    var body: some View {
        let weeks = weeks
        let now = weeks.last, before = weeks.dropLast().last
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit rate this week").font(.subheadline).foregroundStyle(.secondary)
                if let now, now.followed > 0 {
                    Text(now.rate, format: .percent.precision(.fractionLength(0)))
                        .font(Ghenti.font(22, .medium)).monospacedDigit()
                    Text("\(now.edited) of \(now.followed) dictations fixed" + (before.map { $0.followed > 0 ? ". Last week \(Int(($0.rate * 100).rounded()))%." : "." } ?? "."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Nothing yet").font(Ghenti.font(22, .medium))
                    Text("Dictate into any app and fix what Glide got wrong.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if weeks.filter({ $0.followed > 0 }).count >= 2 {
                Chart(weeks.filter { $0.followed > 0 }) {
                    LineMark(x: .value("Week", $0.start), y: .value("Edit rate", $0.rate))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Week", $0.start), y: .value("Edit rate", $0.rate)).symbolSize(16)
                }
                .foregroundStyle(Tokens.tintGraphic)
                .chartYAxis(.hidden).chartXAxis(.hidden)
                .chartYScale(domain: 0...1)
                .frame(width: 180, height: 52)
                .accessibilityLabel("Edit rate over the last eight weeks")
            }
        }
        .card(padding: 18)
    }
}

private struct FixesSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let fixes = Array(app.store.records.filter { !$0.diff.isEmpty }.prefix(100))
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Recent corrections")
            if fixes.isEmpty {
                EmptyNote("Fix a dictation in any app and it shows up here.")
            } else {
                VStack(spacing: 0) {
                    ForEach(fixes) { record in
                        FixRow(record: record)
                        if record.id != fixes.last?.id { Divider().padding(.leading, 12) }
                    }
                }
                .card(padding: 6)
            }
        }
    }

}

/// A word Glide listens for. Hovering offers to forget it.
private struct WordChip: View {
    let entry: DictionaryEntry
    /// Sized for a row's detail line.
    var small = false
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Text(entry.word).font(Ghenti.font(small ? 11 : 14, .medium))
            if !small { Spacer(minLength: 0) }
            if hovering {
                Button("Forget \(entry.word)", systemImage: "xmark") { forget() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9, weight: .bold))
            }
        }
        .foregroundStyle(small ? Tokens.tint : Tokens.ink)
        .padding(.horizontal, small ? 8 : 14).padding(.vertical, small ? 2 : 11)
        .background(small ? Tokens.tint.opacity(0.1) : Tokens.cardFill, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(small ? .clear : Tokens.rule))
        .contentShape(Rectangle())
        .contextMenu { Button("Forget word", role: .destructive, action: forget) }
        .onHover { hovering = $0 }
        .help(entry.source == .user ? "Added by you" : entry.heardAs.first.map { "Heard as “\($0)”" } ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.word)
        .accessibilityAction(named: "Forget") { forget() }
    }

    private func forget() { app.store.remove(entries: [entry.id]) }
}

private struct FixRow: View {
    let record: DictationRecord
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    var body: some View {
        let taught = app.store.dictionary.filter { $0.record == record.id }
        let action = record.excluded == true ? "Learn From It" : "Not a Fix"
        VStack(alignment: .leading, spacing: 6) {
            Text(EditMarks.text(for: record)).textSelection(.enabled)
            HStack(spacing: 8) {
                Text(EditMarks.summary(for: record)).font(Ghenti.font(12))
                if let name = record.appName { Text(name) }
                Text(record.time, format: .relative(presentation: .named))
                Spacer()
                Button(action) { toggle() }
                    .buttonStyle(.borderless).opacity(hovering || record.excluded == true ? 1 : 0)
                ForEach(taught) { WordChip(entry: $0, small: true) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAction(named: action) { toggle() }
    }

    private func toggle() { app.setExcluded(record.id, record.excluded != true) }
}

/// How often Glide could follow your edits in each app. Terminals and some web apps may not allow it.
private struct AppsSection: View {
    let records: [DictationRecord]
    @State private var expanded = false

    private var apps: [(id: String, name: String, followed: Int, total: Int)] {
        Dictionary(grouping: records.filter { $0.verdict != .pending && $0.skipReason != .learningOff }) { $0.app ?? "" }
            .map { id, group in
                (id, group[0].appName ?? "Unknown app", group.filter { $0.verdict == .edited || $0.verdict == .untouched }.count, group.count)
            }
            .sorted { $0.total > $1.total }
    }

    var body: some View {
        let apps = apps
        if !apps.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(spacing: 0) {
                    ForEach(apps, id: \.id) { app in
                        HStack {
                            Text(app.name)
                            Spacer()
                            Text("followed \(app.followed) of \(app.total)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .accessibilityElement(children: .combine)
                    }
                }
                .card(padding: 6)
                .padding(.top, 10)
            } label: {
                SectionTitle("Apps")
            }
        }
    }
}

extension DictationRecord {
    /// True when at least one span trains something and the user hasn't ruled the record out.
    var teaches: Bool { excluded != true && diff.contains { $0.kind != .rewrite && $0.kind != .addition } }

    @MainActor var appName: String? { InstalledApp.find(app)?.name }
}

/// An app's name and icon, kept after the first lookup because each one reads the disk.
@MainActor enum InstalledApp {
    private static var found: [String: (name: String, icon: NSImage)] = [:]

    static func find(_ id: String?) -> (name: String, icon: NSImage)? {
        guard let id else { return nil }
        if let app = found[id] { return app }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        let app = (name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
        found[id] = app
        return app
    }
}

/// Draws an edit on the text: removed words struck through, replacements dotted underneath, added words underlined.
enum EditMarks {
    static func text(for record: DictationRecord) -> AttributedString {
        guard let final = record.finalText, !record.diff.isEmpty else { return AttributedString(record.finalText ?? record.refinedText) }
        let pasted = record.refinedText.split(whereSeparator: \.isWhitespace).map(String.init)
        let kept = final.split(whereSeparator: \.isWhitespace).map(String.init)
        var out = AttributedString()
        var p = 0
        func add(_ words: ArraySlice<String>, _ style: (inout AttributedString) -> Void = { _ in }) {
            guard !words.isEmpty else { return }
            if !out.characters.isEmpty { out += AttributedString(" ") }  // unstyled, so marks start on the word
            var piece = AttributedString(words.joined(separator: " "))
            style(&piece)
            out += piece
        }
        for span in record.diff.sorted(by: { $0.pastedWords.lowerBound < $1.pastedWords.lowerBound })
        where span.pastedWords.upperBound <= pasted.count && span.finalWords.upperBound <= kept.count {
            add(pasted[p..<max(p, span.pastedWords.lowerBound)])
            let replaced = !span.pastedWords.isEmpty && !span.finalWords.isEmpty
            add(pasted[span.pastedWords]) {
                $0.swiftUI.strikethroughStyle = .single
                $0.swiftUI.foregroundColor = .secondary
            }
            add(kept[span.finalWords]) {
                $0.swiftUI.underlineStyle = replaced ? Text.LineStyle(pattern: .dot) : .single
                $0.swiftUI.foregroundColor = Tokens.tint
            }
            p = max(p, span.pastedWords.upperBound)
        }
        add(pasted[min(p, pasted.count)...])
        return out
    }

    /// "misheard · formatting", or "not used" when nothing in the edit trains anything.
    static func summary(for record: DictationRecord) -> String {
        guard record.teaches else { return "not used" }
        var seen: [EditSpan.Kind] = []
        for span in record.diff where span.kind != .rewrite && span.kind != .addition && !seen.contains(span.kind) { seen.append(span.kind) }
        return seen.map(\.rawValue).joined(separator: " · ")
    }
}
