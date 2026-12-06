import AppKit
import Charts
import GlideCore
import SwiftUI

/// What Glide picked up from your fixes, from the result down to the evidence.
struct LearnedView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let count = app.store.dictionary.count
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text(count == 0 ? "Nothing learned yet" : count == 1 ? "1 word learned" : "\(count) words learned")
                    .font(.system(size: 24, weight: .semibold, design: .rounded)).lineLimit(1)
                EditRate(records: app.store.records)
                FixesSection()
                AppsSection(records: app.store.records)
            }
            .padding([.horizontal, .bottom], 28).padding(.top, 8)
            .frame(maxWidth: Tokens.contentWidth)
            .frame(maxWidth: .infinity)
        }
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
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("\(now.edited) of \(now.followed) dictations fixed" + (before.map { $0.followed > 0 ? ". Last week \(Int(($0.rate * 100).rounded()))%." : "." } ?? "."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Nothing yet").font(.system(size: 26, weight: .semibold, design: .rounded))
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

/// Your fixes, each with the words it taught, and above them the words not tied to a fix on screen.
private struct FixesSection: View {
    @Environment(AppModel.self) private var app
    @State private var adding = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let fixes = Array(app.store.records.filter { !$0.diff.isEmpty }.prefix(100))
        let shown = Set(fixes.map(\.id))
        // The words you added, and learned ones whose dictation has left history.
        let loose = app.store.dictionary.filter { $0.record.map { !shown.contains($0) } ?? true }.sorted { $0.added > $1.added }
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Fixes") {
                Button("Add a Word", systemImage: "plus") {
                    adding = true
                    focused = true
                }
                .buttonStyle(.borderless)
            }
            if !loose.isEmpty || adding {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Glide also listens for these.").font(.callout).foregroundStyle(.secondary)
                    Flow {
                        ForEach(loose) { WordChip(entry: $0) }
                        if adding { newWord }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 16)
            }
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

    private var newWord: some View {
        TextField("New word", text: $draft)
            .textFieldStyle(.plain).font(.system(size: 13, weight: .medium))
            .focused($focused)
            .frame(width: 120)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(Tokens.tint.opacity(0.6)))
            .onSubmit {
                let word = draft.trimmingCharacters(in: .whitespaces)
                if !word.isEmpty { app.store.upsert(DictionaryEntry(word: word)) }
                draft = ""
                adding = false
            }
            .onExitCommand {
                draft = ""
                adding = false
            }
            .onChange(of: focused) { if !focused, draft.isEmpty { adding = false } }
            .accessibilityLabel("New word for Glide to listen for")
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
            Text(entry.word).font(.system(size: small ? 11 : 13, weight: .medium))
            if hovering {
                Button("Forget \(entry.word)", systemImage: "xmark") { forget() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9, weight: .bold))
            }
        }
        .foregroundStyle(Tokens.tint)
        .padding(.horizontal, small ? 8 : 10).padding(.vertical, small ? 1 : 4)
        .background(Capsule().fill(Tokens.tint.opacity(0.1)))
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
                Text(EditMarks.summary(for: record)).font(.system(.caption, design: .serif)).italic()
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

/// Chips in rows, wrapping at the container's width.
private struct Flow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in rows(bounds.width, subviews) {
            for (index, x) in row.items {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(items: [(Int, CGFloat)], y: CGFloat, width: CGFloat, height: CGFloat)] {
        var rows: [(items: [(Int, CGFloat)], y: CGFloat, width: CGFloat, height: CGFloat)] = []
        var items: [(Int, CGFloat)] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                rows.append((items, y, x - spacing, height))
                (items, x, y, height) = ([], 0, y + height + spacing, 0)
            }
            items.append((index, x))
            x += size.width + spacing
            height = max(height, size.height)
        }
        if !items.isEmpty { rows.append((items, y, x - spacing, height)) }
        return rows
    }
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

    var appName: String? {
        guard let app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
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
