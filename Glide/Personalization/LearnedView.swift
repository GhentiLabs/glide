import AppKit
import Charts
import GlideCore
import SwiftUI

/// The words Glide listens for, and every correction it learned from.
struct LearnedView: View {
    @Environment(AppModel.self) private var app

    @State private var query = ""
    @AppStorage("learnFromEdits") private var learn = true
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
        let spellings = app.personalization.spellings.rules.filter {
            query.isEmpty || $0.word.localizedCaseInsensitiveContains(query) || $0.heard.localizedCaseInsensitiveContains(query)
        }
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
        if !spellings.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Contextual spellings").font(Ghenti.font(15, .medium))
                Text(learn ? "Glide uses repeated corrections when the surrounding words match. No training required."
                           : "Turn on Learn from my edits to use these spellings.")
                    .font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
                ForEach(spellings) { rule in
                    Toggle("\(rule.heard) → \(rule.word)", isOn: Binding {
                        !app.personalization.pausedSpellings.contains(rule.id)
                    } set: { enabled in
                        if enabled { app.personalization.pausedSpellings.remove(rule.id) }
                        else { app.personalization.pausedSpellings.insert(rule.id) }
                    })
                    .toggleStyle(.switch).disabled(!learn)
                    .accessibilityLabel("Spell \(rule.heard) as \(rule.word) in matching phrases")
                }
            }
            .card(padding: 18)
        }
        if words.isEmpty && spellings.isEmpty {
            EmptyNote(query.isEmpty ? "Your saved words will appear here." : "No matching words.")
        } else if !words.isEmpty {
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

    private func forget() {
        // A short name may still have enough evidence in history to stand on its own.
        for rule in app.personalization.spellings.rules where rule.word.caseInsensitiveCompare(entry.word) == .orderedSame {
            app.personalization.pausedSpellings.insert(rule.id)
        }
        app.store.remove(entries: [entry.id])
    }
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
@MainActor enum EditMarks {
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

    /// Which word Glide wrote a character belongs to, for playing from it.
    static let word = NSAttributedString.Key("glide.word")

    static let font = Ghenti.nsFont(15)
    private static let plain: [NSAttributedString.Key: Any] = {
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = 5
        return [.font: font, .foregroundColor: NSColor(Tokens.ink), .paragraphStyle: lines]
    }()
    /// How new words look as they're typed.
    static let typed = plain.merging(attributes((text: "", mark: .added, index: nil, change: nil), marking: nil)) { $1 }

    /// The dictation as the user left it, its changes marked. Words they took out stand in their old places as pictures, which
    /// can't be typed into. Without the pictures it is exactly the text that gets saved.
    static func transcript(of record: DictationRecord, marking change: Int?) -> NSAttributedString {
        let final = record.finalText ?? record.refinedText
        let words = final.split(whereSeparator: \.isWhitespace).map { NSRange($0.startIndex..<$0.endIndex, in: final) }
        let out = NSMutableAttributedString(string: final, attributes: plain)
        var removed: [Piece] = [], places: [Int] = [], next = 0, last: Piece?
        for piece in pieces(of: record) {
            if piece.mark == .removed {
                removed.append(piece)
                places.append(next)
            } else if words.indices.contains(next) {
                // The mark runs on between words of one change.
                let runsOn = piece.change != nil && last?.change == piece.change && last?.mark == piece.mark
                let start = runsOn ? NSMaxRange(words[next - 1]) : words[next].location
                out.addAttributes(attributes(piece, marking: change), range: NSRange(location: start, length: NSMaxRange(words[next]) - start))
                next += 1
            }
            last = piece
        }
        for i in removed.indices.reversed() {
            let atEnd = places[i] >= words.count, first = i == 0 || places[i - 1] != places[i], last = i + 1 == removed.count || places[i + 1] != places[i]
            let picture = NSMutableAttributedString(attachment: picture(
                of: removed[i].text, spaceBefore: atEnd && first, spaceAfter: !(atEnd && last), runsOn: !last && removed[i + 1].change == removed[i].change))
            picture.addAttributes(plain.merging(attributes(removed[i], marking: change)) { $1 }, range: NSRange(location: 0, length: 1))
            out.insert(picture, at: atEnd ? words.last.map(NSMaxRange) ?? 0 : words[places[i]].location)
        }
        assert(withoutPictures(out.string) == final)
        return out
    }

    static func withoutPictures(_ text: String) -> String { text.replacing("\u{FFFC}", with: "") }

    private static func attributes(_ piece: Piece, marking change: Int?) -> [NSAttributedString.Key: Any] {
        var out: [NSAttributedString.Key: Any] = [:]
        switch piece.mark {
        case .kept, .removed: break  // a removed word's picture has its line
        case .replaced, .added:
            out[.underlineStyle] = (piece.mark == .added ? .single : [.single, .patternDot] as NSUnderlineStyle).rawValue
            out[.foregroundColor] = NSColor(Tokens.tint)
        }
        if let change, piece.change == change { out[.backgroundColor] = NSColor(Tokens.tint.opacity(0.12)) }
        if let index = piece.index { out[word] = index }
        return out
    }

    /// A struck-out word with the spaces around it. The line runs on through the space after it to the next one.
    private static func picture(of word: String, spaceBefore: Bool, spaceAfter: Bool, runsOn: Bool) -> NSTextAttachment {
        let text = NSAttributedString(string: word, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        let font = font, space = NSAttributedString(string: " ", attributes: [.font: font]).size().width, width = text.size().width
        let start = spaceBefore ? space : 0
        let size = CGSize(width: start + width + (spaceAfter ? space : 0), height: font.ascender - font.descender)
        let image = NSImage(size: size, flipped: false) { _ in
            text.draw(with: CGRect(x: start, y: -font.descender, width: width, height: 0), options: [])  // from the baseline
            NSColor.secondaryLabelColor.setFill()
            CGRect(x: start, y: -font.descender + font.xHeight / 2, width: width + (runsOn ? space : 0), height: 1).fill(using: .sourceOver)
            return true
        }
        image.cacheMode = .never  // so it follows light and dark
        image.accessibilityDescription = word
        let picture = NSTextAttachment()
        picture.image = image
        picture.bounds = CGRect(x: 0, y: font.descender, width: size.width, height: size.height)
        return picture
    }

    /// "Misheard, My change", or "Not used" when the user ruled the edit out.
    static func summary(for record: DictationRecord) -> String {
        if record.excluded == true { return "Not used" }
        let found = EditSpan.Cause.allCases.filter { cause in record.diff.contains { $0.cause == cause } }.map(\.title)
        return (found + (record.diff.contains { $0.cause == nil } ? ["Unclear"] : [])).joined(separator: ", ")
    }
}
