import AppKit
import Charts
import GlideCore
import SwiftUI

/// The words Glide listens for, and every correction it learned from.
struct LearnedView: View {
    @Environment(AppModel.self) private var app

    @State private var query = ""
    @State private var adding = false
    @State private var draft = ""

    var body: some View {
        @Bindable var app = app
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        PageHeading(title: "Dictionary", subtitle: "Names, terms and corrections Glide learns from you.")
                        Button("Add word", systemImage: "plus") { adding = true }.buttonStyle(GlideButton())
                    }
                    HStack {
                        PageTabs(first: "Words", second: "Corrections", showSecond: $app.showsCorrections)
                        Spacer()
                        SearchPill(query: $query, prompt: app.showsCorrections ? "Search corrections" : "Search dictionary")
                    }
                    if app.showsCorrections {
                        EditRate(records: app.store.records)
                        CorrectionsView(query: query, scroll: scroll)
                        AppsSection(records: app.store.records)
                    } else {
                        dictionary
                    }
                }
                .pageInsets().frame(maxWidth: Tokens.contentWidth).frame(maxWidth: .infinity)
            }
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
                app.showsCorrections = false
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
        HStack(alignment: .center, spacing: 10) {
            if let now, now.followed > 0 {
                Text(now.rate, format: .percent.precision(.fractionLength(0))).font(Ghenti.font(20, .medium)).monospacedDigit()
                Text("of dictations corrected this week, \(now.edited) of \(now.followed)" + (before.map { $0.followed > 0 ? ". Last week \(Int(($0.rate * 100).rounded()))%." : "." } ?? "."))
                    .font(Ghenti.font(13)).foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No dictations followed this week").font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
            }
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
                .frame(width: 130, height: 28)
                .accessibilityLabel("Edit rate over the last eight weeks")
            }
        }
        .card(padding: 14)
    }
}

/// A word Glide listens for. Hovering offers to forget it.
private struct WordChip: View {
    let entry: DictionaryEntry
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Text(entry.word).font(Ghenti.font(14, .medium))
            Spacer(minLength: 0)
            if hovering {
                Button("Forget \(entry.word)", systemImage: "xmark") { forget() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9, weight: .bold))
            }
        }
        .foregroundStyle(Tokens.ink)
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Tokens.cardFill, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Tokens.rule))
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
    private enum Mark { case kept, removed, replaced, added }
    /// A word, how the edit left it, its place in the text Glide wrote if it has one, and the change it's part of.
    private typealias Piece = (text: String, mark: Mark, index: Int?, change: Int?)

    private static func pieces(of record: DictationRecord) -> [Piece] {
        let pasted = record.refinedText.split(whereSeparator: \.isWhitespace).map(String.init)
        let kept = (record.finalText ?? record.refinedText).split(whereSeparator: \.isWhitespace).map(String.init)
        var pieces: [Piece] = [], p = 0
        for (change, span) in record.diff.enumerated().sorted(by: { $0.element.pastedWords.lowerBound < $1.element.pastedWords.lowerBound })
        where span.pastedWords.upperBound <= pasted.count && span.finalWords.upperBound <= kept.count {
            pieces += (p..<max(p, span.pastedWords.lowerBound)).map { (pasted[$0], .kept, $0, nil) }
            pieces += span.pastedWords.map { (pasted[$0], .removed, $0, change) }
            pieces += span.finalWords.map { (kept[$0], span.pastedWords.isEmpty ? .added : .replaced, nil, change) }
            p = max(p, span.pastedWords.upperBound)
        }
        return pieces + (min(p, pasted.count)..<pasted.count).map { (pasted[$0], .kept, $0, nil) }
    }

    private static func draw(_ pieces: some Collection<Piece>, _ style: (inout AttributedString, Piece) -> Void = { _, _ in }) -> AttributedString {
        var out = AttributedString(), last: Piece?
        func add(_ piece: Piece) {
            var text = marked(piece.text, piece.mark)
            style(&text, piece)
            out += text
        }
        for piece in pieces {
            // The mark runs on between words of one change, and starts on the word.
            if let last { add((" ", last.mark == piece.mark ? last.mark : .kept, nil, last.change == piece.change ? last.change : nil)) }
            add(piece)
            last = piece
        }
        return out
    }

    private static func marked(_ text: String, _ mark: Mark) -> AttributedString {
        var text = AttributedString(text)
        switch mark {
        case .kept: break
        case .removed:
            text.swiftUI.strikethroughStyle = .single
            text.swiftUI.foregroundColor = .secondary
        case .replaced, .added:
            text.swiftUI.underlineStyle = mark == .added ? .single : Text.LineStyle(pattern: .dot)
            text.swiftUI.foregroundColor = Tokens.tint
        }
        return text
    }

    static func text(for record: DictationRecord) -> AttributedString {
        record.diff.isEmpty ? AttributedString(record.finalText ?? record.refinedText) : draw(pieces(of: record))
    }

    /// The changes with a few words around each, for one line.
    static func line(for record: DictationRecord) -> AttributedString {
        let pieces = pieces(of: record)
        let changed = pieces.indices.filter { pieces[$0].mark != .kept }.map { $0..<$0 + 1 }
        var out = AttributedString()
        for part in excerpts(around: changed, of: pieces.count, margin: 4) {
            if part.lowerBound > 0 { out += AttributedString(out.characters.isEmpty ? "… " : " … ") }
            out += draw(pieces[part])
        }
        return out
    }

    /// The whole dictation, with one change and the word being said marked. Each word Glide wrote is a link that `word(in:)` reads.
    static func transcript(of record: DictationRecord, marking change: Int?, saying: Int?, playable: Bool) -> AttributedString {
        draw(pieces(of: record)) { word, piece in
            if let change, piece.change == change { word.swiftUI.backgroundColor = Tokens.tint.opacity(0.12) }
            guard let index = piece.index else { return }
            if playable { word.link = URL(string: "glide-word:\(index)") }
            if index == saying { word.swiftUI.backgroundColor = Tokens.tint.opacity(0.3) }
        }
    }

    static func word(in url: URL) -> Int? {
        url.scheme == "glide-word" ? Int(url.absoluteString.dropFirst("glide-word:".count)) : nil
    }

    /// "Misheard, My change", or "Not used" when the user ruled the edit out.
    static func summary(for record: DictationRecord) -> String {
        if record.excluded == true { return "Not used" }
        let found = EditSpan.Cause.allCases.filter { cause in record.diff.contains { $0.cause == cause } }.map(\.title)
        return (found + (record.diff.contains { $0.cause == nil } ? ["Unclear"] : [])).joined(separator: ", ")
    }
}
