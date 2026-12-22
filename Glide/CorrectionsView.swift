import GlideCore
import Learning
import SwiftUI

/// A fix, with why Glide wants it checked if it does.
struct Correction: Identifiable {
    let record: DictationRecord
    let doubt: Labeller.Doubt?
    var id: UUID { record.id }

    @MainActor static func all(in app: AppModel) -> [Correction] {
        app.store.records.filter { !$0.diff.isEmpty }.map { record in
            Correction(record: record, doubt: Labeller.doubt(record) { !AppModel.isCommonWord($0) })
        }
    }

    enum Filter: CaseIterable {
        case toCheck, all, misheard, cleanup, mine

        var title: String {
            switch self {
            case .toCheck: "To check"
            case .all: "All"
            case .misheard: EditSpan.Cause.misheard.title
            case .cleanup: EditSpan.Cause.cleanup.title
            case .mine: "My changes"
            }
        }
    }

    func matches(_ filter: Filter) -> Bool {
        let has = { (cause: EditSpan.Cause) in record.excluded != true && record.diff.contains { $0.cause == cause } }
        return switch filter {
        case .toCheck: doubt != nil
        case .all: true
        case .misheard: has(.misheard)
        case .cleanup: has(.cleanup)
        case .mine: has(.mine)
        }
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [record.refinedText, record.finalText ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

extension EditSpan.Cause {
    var title: String {
        switch self {
        case .misheard: "Misheard"
        case .cleanup: "Cleanup"
        case .mine: "My change"
        }
    }
}

/// Every fix, one line each. One opens at a time, to hear it, say why each part changed, and move on to the next.
struct CorrectionsView: View {
    let query: String
    let scroll: ScrollViewProxy
    @Environment(AppModel.self) private var app

    var body: some View {
        // Worked out here, away from the list's own state, because checking the spelling of every fix takes a while.
        let words = app.store.dictionary.compactMap { entry in Labeller.doubt(entry, isCommonWord: AppModel.isCommonWord).map { (entry, $0) } }
        CorrectionList(all: Correction.all(in: app).filter { $0.matches(query) }, words: query.isEmpty ? words : [], scroll: scroll)
    }
}

private struct CorrectionList: View {
    let all: [Correction]
    let words: [(entry: DictionaryEntry, doubt: Labeller.WordDoubt)]
    let scroll: ScrollViewProxy
    @Environment(AppModel.self) private var app
    @AppStorage("playCorrections") private var playsAsYouGo = false
    @State private var picked: Correction.Filter?
    @State private var open: UUID?
    /// The part of the open fix the number keys choose for.
    @State private var change = 0
    /// The text being edited. Kept here because a list drops its rows' own state when they scroll away.
    @State private var draft: String?
    @FocusState private var focused: Bool

    private var filter: Correction.Filter { picked ?? (count(.toCheck) > 0 ? .toCheck : .all) }
    private func count(_ filter: Correction.Filter) -> Int { all.filter { $0.matches(filter) }.count + (filter == .toCheck ? words.count : 0) }

    var body: some View {
        let filter = filter
        // The open one stays put when an answer means it no longer matches, until the user moves on.
        let shown = all.filter { $0.matches(filter) || $0.id == open }
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    chips(filter)
                    Spacer(minLength: 12)
                    playToggle
                }
                VStack(alignment: .leading, spacing: 12) {
                    chips(filter)
                    playToggle
                }
            }
            if shown.isEmpty, filter != .toCheck || words.isEmpty {
                EmptyNote(all.isEmpty ? "Fix a dictation in any app and it shows up here." : filter == .toCheck ? "Nothing to check." : "No corrections here.")
            } else {
                LazyVStack(spacing: 0) {
                    if filter == .toCheck {
                        ForEach(words, id: \.entry.id) { item in
                            WordReviewRow(entry: item.entry, doubt: item.doubt)
                            if item.entry.id != words.last?.entry.id || !shown.isEmpty { Divider().padding(.horizontal, 12) }
                        }
                    }
                    ForEach(shown) { item in
                        row(item, in: shown).id(item.id)
                        if item.id != shown.last?.id { Divider().padding(.horizontal, 12) }
                    }
                }
                .card(padding: 6)
            }
        }
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard draft == nil else { return .ignored }
            move(press.key == .downArrow ? 1 : -1, in: shown)
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            guard draft == nil, press.modifiers.isDisjoint(with: [.command, .control, .option]), let item = shown.first(where: { $0.id == open })
            else { return .ignored }
            switch press.key {
            case .space: app.player.toggle(item.record)
            case .return: approve(item, in: shown)
            case "\u{7F}", .deleteForward: ignore(item)  // what a Mac's Delete key sends; SwiftUI's `.delete` is U+0008
            case .escape: open = nil
            default:
                guard let number = Int(press.characters), (1...EditSpan.Cause.allCases.count).contains(number) else { return .ignored }
                choose(EditSpan.Cause.allCases[number - 1], for: change, in: item)
            }
            return .handled
        }
        // The keys come back after an edit, on the first change, since there may be fewer now.
        .onChange(of: draft == nil) { _, done in if done { (focused, change) = (true, 0) } }
        .onAppear {
            focused = true
            picked = filter  // so answering the last question doesn't switch the list
            // Starting on the first question shows what this page is for.
            if filter == .toCheck, let first = shown.first { show(first.id) }
        }
        .onDisappear { app.player.stop() }
    }

    private func chips(_ filter: Correction.Filter) -> some View {
        HStack(spacing: 6) {
            ForEach(Correction.Filter.allCases, id: \.self) { option in
                FilterChip(title: option.title, count: count(option), selected: option == filter) {
                    (picked, open, draft, focused) = (option, nil, nil, true)
                }
            }
        }
    }

    private var playToggle: some View {
        Toggle("Play when opened", isOn: $playsAsYouGo).toggleStyle(.switch).controlSize(.mini)
            .font(Ghenti.font(12)).foregroundStyle(Tokens.muted).fixedSize()
    }

    @ViewBuilder private func row(_ item: Correction, in shown: [Correction]) -> some View {
        if item.id == open {
            OpenCorrection(
                item: item, change: $change, draft: $draft, choose: { choose($0, for: $1, in: item) }, approve: { approve(item, in: shown) },
                ignore: { ignore(item) }, close: { open = nil })
        } else {
            CorrectionLine(item: item) { show(item.id) }
        }
    }

    private func show(_ id: UUID?) {
        app.player.stop()
        (open, change, draft, focused) = (id, 0, nil, true)
        guard let id, let record = all.first(where: { $0.id == id })?.record else { return }
        change = record.diff.firstIndex { $0.cause == nil } ?? 0
        scroll.scrollTo(id)
        if playsAsYouGo { app.player.toggle(record) }
    }

    private func move(_ step: Int, in shown: [Correction]) {
        guard let at = shown.firstIndex(where: { $0.id == open }) else { return show(step > 0 ? shown.first?.id : shown.last?.id) }
        if shown.indices.contains(at + step) { show(shown[at + step].id) }
    }

    private func choose(_ cause: EditSpan.Cause, for change: Int, in item: Correction) {
        guard item.record.excluded != true else { return }
        app.decide(item.id, change: change, cause)
        if item.record.diff.indices.contains(change + 1) { self.change = change + 1 }
    }

    /// "Looks Right", and on to the next one.
    private func approve(_ item: Correction, in shown: [Correction]) {
        let at = shown.firstIndex { $0.id == item.id } ?? 0
        let next = shown.indices.contains(at + 1) ? shown[at + 1].id : nil
        app.confirm(item.id)
        show(next)
    }

    private func ignore(_ item: Correction) { app.setExcluded(item.id, item.record.excluded != true) }
}

private struct FilterChip: View {
    let title: String
    let count: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Text(count, format: .number).monospacedDigit().foregroundStyle(Tokens.muted)
            }
            .font(Ghenti.font(12, .medium)).foregroundStyle(selected ? Tokens.ink : Tokens.muted)
            .padding(.horizontal, 11).frame(height: 28)
            .background(selected ? Tokens.well : .clear, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(selected ? Tokens.ink.opacity(0.3) : Tokens.rule))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize().accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A closed fix: its changes in a few words of context, and why they changed.
private struct CorrectionLine: View {
    let item: Correction
    let action: () -> Void
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    private var record: DictationRecord { item.record }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Color.clear
                if hovering, app.audio.has(record.id) {
                    Button("Play", systemImage: app.player.playing == record.id ? "stop.fill" : "play.fill") { app.player.toggle(record) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tokens.tint)
                } else if item.doubt != nil {
                    Circle().fill(Tokens.tint).frame(width: 7, height: 7).accessibilityLabel("To check")
                } else if record.confirmed == true {
                    Image(systemName: "checkmark").foregroundStyle(Tokens.muted).accessibilityLabel("Checked")
                }
            }
            .font(.system(size: 11, weight: .semibold)).frame(width: 16, height: 16)
            Text(EditMarks.line(for: record)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(EditMarks.summary(for: record)).font(Ghenti.font(12)).foregroundStyle(item.doubt == nil ? Tokens.muted : Tokens.tint)
            if let app = InstalledApp.find(record.app) {
                Image(nsImage: app.icon).resizable().frame(width: 15, height: 15).help(app.name).accessibilityLabel(app.name)
            }
            Text(record.time, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                .font(Ghenti.font(12)).monospacedDigit().foregroundStyle(Tokens.muted).frame(width: 58, alignment: .trailing)
        }
        .opacity(record.excluded == true ? 0.5 : 1)
        .padding(.horizontal, 10).frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 9).fill(Tokens.well.opacity(hovering ? 1 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction(.default, action)
    }
}

/// The open fix: hear it, say why each part changed, and move on.
private struct OpenCorrection: View {
    let item: Correction
    @Binding var change: Int
    @Binding var draft: String?
    let choose: (EditSpan.Cause, Int) -> Void
    let approve: () -> Void
    let ignore: () -> Void
    let close: () -> Void
    @Environment(AppModel.self) private var app
    @FocusState private var editing: Bool
    @State private var selection: TextSelection?

    private var record: DictationRecord { item.record }

    private var question: String? {
        switch item.doubt {
        case .misspelled(let word): "“\(word)” isn't a word. Glide may have read the field before you finished."
        case .mostlyChanged: "Most of this changed, so Glide may have read the wrong text."
        case .hardToLearn: "Training couldn't learn this. It may disagree with your other corrections."
        case .unclear(let word): "Glide can't hear “\(word)” in the recording."
        case nil: nil
        }
    }

    /// The change to point out in the text and the recording. With only one, there's nothing to tell apart.
    private var marked: Int? { record.diff.count > 1 && record.excluded != true ? change : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if app.audio.has(record.id) {
                PlayerBar(record: record, marked: marked, showsKey: draft == nil)
            } else {
                Text("No recording was kept for this one.").font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
            }
            if draft == nil {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    Transcript(record: record, marked: marked, playable: app.audio.has(record.id)).frame(maxWidth: .infinity, alignment: .leading)
                    editButton
                }
                Divider()
                changes
                Divider()
            } else {
                editor
            }
            footer
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Tokens.well))
        .padding(.vertical, 6)
        .task(id: record.id) { await app.player.load(record) }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if let app = InstalledApp.find(record.app) {
                Image(nsImage: app.icon).resizable().frame(width: 15, height: 15).accessibilityHidden(true)
                Text(app.name)
            }
            Text(record.time, format: .dateTime.weekday().month().day().hour().minute())
            Spacer()
            Button("Close", systemImage: "chevron.up", action: close).labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
    }

    private var editButton: some View {
        Button {
            draft = record.finalText ?? record.refinedText
            editing = true
        } label: {
            Label("Edit Text", systemImage: "pencil").font(Ghenti.font(12, .medium)).foregroundStyle(Tokens.ink)
                .padding(.horizontal, 11).frame(height: 28)
                .overlay(Capsule(style: .circular).strokeBorder(Tokens.ink.opacity(0.25)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize()
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let question {
                Label { Text(question) } icon: { Image(systemName: "questionmark.circle.fill").foregroundStyle(Tokens.tint) }
                    .font(Ghenti.font(13))
            } else {
                Text("Why did it change?").font(Ghenti.font(12, .medium)).foregroundStyle(Tokens.muted)
            }
            VStack(spacing: 2) {
                ForEach(record.diff.indices, id: \.self) { i in
                    ChangeRow(record: record, index: i, active: i == change && record.excluded != true, marked: i == marked, pick: { change = i }) {
                        change = i
                        choose($0, i)
                    }
                }
            }
            // Takes back the rows' own padding, so their text lines up with everything else.
            .padding(.horizontal, -ChangeRow.inset.width).padding(.bottom, -ChangeRow.inset.height)
            .opacity(record.excluded == true ? 0.45 : 1).disabled(record.excluded == true)
        }
    }

    /// What Glide wrote stays in view, since the field only has what it was changed to.
    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Glide wrote").font(Ghenti.font(12, .medium)).foregroundStyle(Tokens.muted)
            Text(record.refinedText).font(Ghenti.font(15)).lineSpacing(5).foregroundStyle(Tokens.muted).padding(.bottom, 8)
            Text("It should say").font(Ghenti.font(12, .medium)).foregroundStyle(Tokens.muted)
            field
        }
    }

    /// Return saves, Escape cancels.
    private var field: some View {
        TextField("It should say", text: Binding(get: { draft ?? "" }, set: { draft = $0 }), selection: $selection, axis: .vertical)
            .textFieldStyle(.plain).labelsHidden().font(Ghenti.font(15)).focused($editing)
            .onSubmit(save).onExitCommand { draft = nil }
            // A field selects everything when it gets focus, and then one key would replace the whole text.
            .onChange(of: editing) { _, now in if now, let draft { selection = TextSelection(insertionPoint: draft.endIndex) } }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Tokens.tint, lineWidth: 1.5))
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let draft {
                Spacer()
                Button("Cancel") { self.draft = nil }.buttonStyle(.borderless)
                Button("Save", action: save).buttonStyle(GlideButton())
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Button(action: ignore) {
                    HStack(spacing: 6) { Text(record.excluded == true ? "Use This Again" : "Don't Use This"); Keycap("⌫", size: 10) }
                }
                Spacer()
                Button(action: approve) {
                    HStack(spacing: 7) { Text("Looks Right"); Keycap("⏎", size: 10) }
                }
                .buttonStyle(GlideButton())
            }
        }
        .buttonStyle(.borderless).font(Ghenti.font(13)).foregroundStyle(Tokens.ink)
    }

    private func save() {
        guard let draft, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        app.correct(record.id, to: draft)
        self.draft = nil
    }
}

/// The whole dictation with its changes marked, following along as the recording plays. Clicking a word plays from there.
/// Its own view, so a word going by redraws only this text. Not selectable, because a selection takes the keys from the page.
private struct Transcript: View {
    let record: DictationRecord
    let marked: Int?
    let playable: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        Text(EditMarks.transcript(of: record, marking: marked, saying: app.player.playing == record.id ? app.player.word : nil, playable: playable))
            .font(Ghenti.font(15)).lineSpacing(5).tint(Tokens.ink)
            .environment(\.openURL, OpenURLAction { url in
                guard let word = EditMarks.word(in: url) else { return .systemAction }
                let start = app.player.tracks[record.id]?.times.indices.contains(word) == true ? app.player.tracks[record.id]?.times[word]?.lowerBound : nil
                app.player.play(record, from: start ?? 0)
                return .handled
            })
    }
}

/// Play, a waveform with the changed words marked, and speed. Clicking or dragging the waveform plays from there.
private struct PlayerBar: View {
    let record: DictationRecord
    let marked: Int?
    /// Space types in the text while it's being edited.
    let showsKey: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.player, playing = player.playing == record.id
        HStack(spacing: 12) {
            Button { player.toggle(record) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Tokens.canvas).frame(width: 30, height: 30).background(Circle().fill(Tokens.tint))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain).accessibilityLabel(playing ? "Stop" : "Play what changed").help("Play what changed")
            if showsKey { Keycap("space", size: 10).foregroundStyle(Tokens.muted) }
            Waveform(record: record, marked: marked)
            Button(player.slower ? "0.7×" : "1×") { player.slower.toggle() }
                .buttonStyle(.borderless).font(Ghenti.font(12, .medium)).monospacedDigit().frame(width: 32, alignment: .trailing)
                .foregroundStyle(player.slower ? Tokens.tint : Tokens.muted).accessibilityLabel("Speed").accessibilityValue(player.slower ? "0.7×" : "1×")
        }
    }
}

private struct Waveform: View {
    let record: DictationRecord
    let marked: Int?
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.player, track = player.tracks[record.id]
        let at = player.playing == record.id ? player.position : nil
        let marks = record.diff.map { span in track?.time(of: span.pastedWords) }
        GeometryReader { space in
            Canvas { ctx, size in
                guard let track else { return }
                let step = size.width / CGFloat(track.levels.count)
                for (i, level) in track.levels.enumerated() {
                    let x = (CGFloat(i) + 0.5) * step, time = (Double(i) + 0.5) / Double(track.levels.count) * track.duration
                    let height = max(2.5, CGFloat(level) * size.height)
                    let change = marks.firstIndex { $0?.contains(time) == true }, played = at.map { time <= $0 } ?? false
                    ctx.fill(
                        Path(roundedRect: CGRect(x: x - step * 0.32, y: (size.height - height) / 2, width: step * 0.64, height: height), cornerRadius: step * 0.32),
                        with: .color(change != nil ? Tokens.tint.opacity(marked == nil || change == marked ? 1 : 0.4) : Tokens.ink.opacity(played ? 0.75 : 0.28)))
                }
                if let at {
                    ctx.fill(Path(CGRect(x: size.width * at / track.duration - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(Tokens.ink))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                guard let track else { return }
                player.play(record, from: track.duration * min(max(drag.location.x / space.size.width, 0), 0.98))
            })
        }
        .frame(height: 30)
        .accessibilityElement().accessibilityLabel("Recording")
        .accessibilityValue(track.map { "\(Int($0.duration.rounded())) seconds" } ?? "")
    }
}

/// One change: what it was, and why. The line under it says what the answer does.
private struct ChangeRow: View {
    let record: DictationRecord
    let index: Int
    /// The number keys choose for this one.
    let active: Bool
    /// It's also marked in the text, to tell it from the others.
    let marked: Bool
    let pick: () -> Void
    let choose: (EditSpan.Cause) -> Void
    @Environment(AppModel.self) private var app

    static let inset = CGSize(width: 10, height: 7)
    private var span: EditSpan { record.diff[index] }

    private var effect: String {
        switch span.cause {
        case .misheard:
            if let word = app.word(taughtBy: span) {
                app.store.dictionary.contains { $0.word.caseInsensitiveCompare(word) == .orderedSame }
                    ? "“\(word)” is in your dictionary" : "Adds “\(word)” to your dictionary"
            } else {
                "Glide already knows this word"
            }
        case .cleanup: "Teaches Glide to write it this way"
        case .mine: "Teaches nothing"
        case nil: "Which was it?"
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                // A set width, so a long change doesn't put its answers somewhere else than the others.
                what.frame(idealWidth: 170, maxWidth: .infinity, alignment: .leading)
                why
            }
            VStack(alignment: .leading, spacing: 8) {
                what
                why
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Self.inset.width).padding(.vertical, Self.inset.height)
        .background(RoundedRectangle(cornerRadius: 9).fill(Tokens.ink.opacity(marked ? 0.05 : 0)))
        .contentShape(Rectangle()).onTapGesture(perform: pick)
        .accessibilityElement(children: .contain).accessibilityLabel("\(span.before) to \(span.after)")
    }

    private var what: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if !span.before.isEmpty { Text(span.before).strikethrough().foregroundStyle(Tokens.muted) }
                if !span.before.isEmpty, !span.after.isEmpty { Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tokens.muted) }
                if !span.after.isEmpty { Text(span.after).foregroundStyle(Tokens.ink) }
            }
            .font(Ghenti.font(14, .medium)).lineLimit(1).truncationMode(.middle)
            Text((span.after.isEmpty ? "Removed · " : span.before.isEmpty ? "Added · " : "") + effect)
                .font(Ghenti.font(12)).foregroundStyle(span.cause == nil ? Tokens.tint : Tokens.muted)
        }
    }

    private var why: some View {
        HStack(spacing: 2) {
            ForEach(Array(EditSpan.Cause.allCases.enumerated()), id: \.element) { number, cause in
                let selected = span.cause == cause
                Button { choose(cause) } label: {
                    HStack(spacing: 5) {
                        Text(cause.title)
                        if active { Keycap("\(number + 1)", size: 9).foregroundStyle(Tokens.muted).accessibilityHidden(true) }
                    }
                    .font(Ghenti.font(12, .medium)).foregroundStyle(selected ? Tokens.ink : Tokens.muted)
                    .frame(width: 100, height: 27)
                    .background {
                        if selected { Capsule().fill(Color(light: 0xFFFFFF, dark: 0x5A5A64)).shadow(color: .black.opacity(0.09), radius: 3, y: 1) }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3).background(Tokens.ink.opacity(0.06), in: Capsule()).fixedSize()
    }
}
