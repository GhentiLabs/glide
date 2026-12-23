import AppKit
import GlideCore
import SwiftUI

struct MainWindow: View {
    enum Section: String { case home, meetings, learned, training, settings }

    /// Stored so a toast's Open can land on a page.
    @AppStorage("mainSection") private var section: Section = .home

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(section: $section)
            Group {
                switch section {
                case .home: HomeView()
                case .meetings: MeetingsView()
                case .learned: LearnedView()
                case .training: TrainingView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Tokens.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Tokens.rule))
            .shadow(color: .black.opacity(0.04), radius: 12, y: 3)
            .padding([.top, .trailing, .bottom], 7)
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: 760, minHeight: 520)
        .font(Ghenti.font(14))
        .foregroundStyle(Tokens.ink)
        .buttonBorderShape(.capsule)
        .background(Tokens.sidebar.ignoresSafeArea())
        .tint(Tokens.tint)
    }
}

/// Keep navigation and account controls in view while the page scrolls.
private struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Binding var section: MainWindow.Section

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                Text("Glide").font(Ghenti.font(20, .medium)).tracking(-0.6)
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 20)
            .accessibilityElement(children: .combine)
            NavItem(title: "Home", icon: .home, selected: section == .home) { section = .home }
            NavItem(title: "Meetings", icon: .meetings, selected: section == .meetings) { section = .meetings }
            if app.meeting != nil {
                Button { app.toggleMeetingPause() } label: {
                    HStack(spacing: 8) {
                        Circle().fill(app.meetingPaused ? .orange : .red).frame(width: 7, height: 7)
                        Text(app.meetingPaused ? "Paused" : "Recording")
                        Spacer()
                        Image(systemName: app.meetingPaused ? "play.fill" : "pause.fill")
                    }
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.leading, 38).padding(.trailing, 12).frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(app.meetingPaused ? "Resume meeting" : "Pause meeting")
            }
            NavItem(title: "Dictionary", icon: .learned, selected: section == .learned) { section = .learned }
            NavItem(title: "Training", icon: .training, selected: section == .training) { section = .training }
            Spacer(minLength: 12)
            UpdateCard()
            NavItem(title: "Settings", icon: .settings, selected: section == .settings) { section = .settings }
            PrivacyCard()
        }
        .padding(.horizontal, 10)
        .frame(width: 206)
        .background(Tokens.sidebar.ignoresSafeArea())
    }
}

private extension MainWindow.Section {
    /// All five marks share an 18-point grid and the same rounded stroke.
    var sidebarMark: Path {
        Path { path in
            switch self {
            case .home:
                path.move(to: CGPoint(x: 2, y: 7.5))
                path.addLine(to: CGPoint(x: 8, y: 2.5))
                path.addQuadCurve(to: CGPoint(x: 10, y: 2.5), control: CGPoint(x: 9, y: 1.6))
                path.addLine(to: CGPoint(x: 16, y: 7.5))
                path.addLine(to: CGPoint(x: 16, y: 14))
                path.addQuadCurve(to: CGPoint(x: 14, y: 16), control: CGPoint(x: 16, y: 16))
                path.addLine(to: CGPoint(x: 4, y: 16))
                path.addQuadCurve(to: CGPoint(x: 2, y: 14), control: CGPoint(x: 2, y: 16))
                path.closeSubpath()
                path.move(to: CGPoint(x: 7, y: 12.5))
                path.addLine(to: CGPoint(x: 11, y: 12.5))
            case .meetings:
                path.addRoundedRect(in: CGRect(x: 1.5, y: 2.5, width: 15, height: 13), cornerSize: CGSize(width: 4, height: 4))
                for (x, h) in [(5.5, 2.0), (9, 6), (12.5, 3)] {
                    path.move(to: CGPoint(x: x, y: 9 - h / 2))
                    path.addLine(to: CGPoint(x: x, y: 9 + h / 2))
                }
            case .learned:
                path.addRoundedRect(in: CGRect(x: 2.5, y: 2, width: 13, height: 14), cornerSize: CGSize(width: 2.5, height: 2.5))
                path.move(to: CGPoint(x: 6, y: 2))
                path.addLine(to: CGPoint(x: 6, y: 16))
                path.move(to: CGPoint(x: 9, y: 6))
                path.addLine(to: CGPoint(x: 12.5, y: 6))
            case .training:
                for (x, y) in [(2.0, 10.0), (7.5, 6), (13, 2)] {
                    path.addRoundedRect(in: CGRect(x: x, y: y, width: 3, height: 16 - y), cornerSize: CGSize(width: 1.5, height: 1.5))
                }
            case .settings:
                for (y, knob) in [(5.5, 11.5), (12.5, 6.5)] {
                    path.move(to: CGPoint(x: 2, y: y))
                    path.addLine(to: CGPoint(x: knob - 2.2, y: y))
                    path.addEllipse(in: CGRect(x: knob - 2.2, y: y - 2.2, width: 4.4, height: 4.4))
                    path.move(to: CGPoint(x: knob + 2.2, y: y))
                    path.addLine(to: CGPoint(x: 16, y: y))
                }
            }
        }
    }
}

/// A page in the sidebar; the current one sits on a card, like the content.
private struct NavItem: View {
    let title: String
    let icon: MainWindow.Section
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                icon.sidebarMark
                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(selected ? Tokens.ink : Tokens.muted)
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text(title).font(Ghenti.font(14, selected ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 37)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9)
                if selected {
                    shape.fill(Tokens.ink.opacity(0.065))
                } else if hovering {
                    shape.fill(.primary.opacity(0.05))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A section heading with a trailing action or search field.
struct SectionTitle<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Ghenti.font(15, .medium)).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String) { self.init(title) { EmptyView() } }
}

/// Empty list message.
struct EmptyNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Ghenti.font(14)).foregroundStyle(Tokens.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.vertical, 10).card()
    }
}

/// Bottom left of the sidebar: the Ghenti account and its sync state.
private struct PrivacyCard: View {
    @Environment(AppModel.self) private var app

    private var account: Account { app.account }

    private var detail: String {
        guard account.user != nil else { return "Not signed in" }
        if !account.syncEnabled { return "Sync is off" }
        if !account.hasKey { return "Vault locked" }
        return account.problem == nil ? "Synced" : "Not synced"
    }

    var body: some View {
        Button {
            if account.user == nil { app.open("ghenti") } else { app.openSettings(.general) }
        } label: {
            HStack(spacing: 10) {
                if let user = account.user {
                    Text(String((user.name ?? user.email ?? "G").prefix(1)).uppercased())
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.background)
                        .frame(width: 32, height: 32).background(Circle().fill(Tokens.ink))
                } else {
                    Image(systemName: "person.crop.circle").font(.system(size: 20)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(account.user.map { $0.name ?? $0.email ?? "Ghenti" } ?? "Ghenti").font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(account.user == nil ? "Sign in with Ghenti" : "Ghenti settings")
        .padding(.horizontal, 6).padding(.vertical, 14)
    }
}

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
        let matching = query.isEmpty ? app.store.records : app.store.records.filter {
            ($0.finalText ?? $0.refinedText).localizedCaseInsensitiveContains(query)
        }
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
                if !app.store.records.isEmpty { Stats(records: app.store.records) }
                GettingStarted()
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("History") { SearchPill(query: $query, prompt: "Search dictations") }
                    if app.store.records.isEmpty {
                        EmptyNote("Hold \(app.shortcuts.dictate.label) in any app and speak. What you say shows up here.")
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
            if app.paused {
                Text("Glide is paused")
                Spacer()
                Button("Resume") { app.paused = false }.buttonStyle(.borderedProminent)
            } else if !app.hasAccessibility {
                Text("Glide needs Accessibility")
                Spacer()
                Button("Open Settings", action: app.guideAccessibility).buttonStyle(.borderedProminent)
            } else if let progress = app.modelProgress, !app.modelFailed {
                Text("Getting ready")
                ProgressView(value: progress).frame(width: 120)
                Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
            } else {
                Text("Hold")
                Text(app.shortcuts.dictate.label).font(Ghenti.font(20, .medium))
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

/// A figure and its unit share a baseline.
struct StatTile: View {
    let title: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 23, weight: .medium, design: .serif)).monospacedDigit()
                Text(unit).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(1).minimumScaleFactor(0.72)
        .accessibilityElement(children: .combine)
    }
}

/// A few first tasks that tick themselves off; the row leaves once they're all done.
private struct GettingStarted: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let dictate = app.shortcuts.dictate.label
        let paste = app.shortcuts.pasteLast.label
        let tasks: [(symbol: String, title: String, detail: String, done: Bool)] = [
            ("mic", "Your first dictation", "Hold \(dictate) anywhere and speak.", !app.store.records.isEmpty),
            ("hand.tap", "Go hands-free", "Double-tap \(dictate), then tap it again to finish.", app.usedHandsFree),
            ("clipboard", "Paste the last one", "Press \(paste) to paste your last dictation again.", app.usedPasteLast),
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

struct SearchPill: View {
    @Binding var query: String
    var prompt = "Search"
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused).font(Ghenti.font(13))
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 13).frame(width: 215, height: 32)
        .background(Tokens.well, in: Capsule())
        .overlay(Capsule().strokeBorder(focused ? Tokens.tint.opacity(0.55) : .clear))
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
        if let draft { model.correct(record.id, to: draft) }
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

    func pageInsets() -> some View {
        padding(.horizontal, 34).padding(.vertical, 31)
    }
}

struct PageHeading: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Ghenti.font(20, .semibold)).tracking(-0.5).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(Ghenti.font(13)).foregroundStyle(Tokens.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GlideButton: ButtonStyle {
    var secondary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Ghenti.font(13, .medium))
            .foregroundStyle(configuration.role == .destructive ? Ghenti.error : secondary ? Tokens.ink : Tokens.canvas)
            .padding(.horizontal, 15).frame(minHeight: 33)
            .background(secondary ? Tokens.well : Tokens.ink, in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.42)
    }
}

/// An outlined circle around a symbol, for a menu or action beside a GlideButton.
struct CircleButton: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold)).foregroundStyle(Tokens.ink)
            .frame(width: 33, height: 33)
            .background(hovering || configuration.isPressed ? Tokens.well : Tokens.cardFill, in: Circle())
            .overlay(Circle().strokeBorder(Tokens.ink.opacity(hovering ? 0.45 : 0.25)))
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}

struct PageTabs: View {
    let titles: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let selected = index == selection
                Button { selection = index } label: {
                    Text(title).font(Ghenti.font(13, .medium))
                        .foregroundStyle(selected ? Tokens.ink : Tokens.muted)
                        .padding(.horizontal, 13).frame(height: 30)
                        .background {
                            if selected { Capsule().fill(Tokens.raised).shadow(color: .black.opacity(0.09), radius: 3, y: 1) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3).background(Tokens.well, in: Capsule()).fixedSize()
    }
}

extension PageTabs {
    init(first: String, second: String, showSecond: Binding<Bool>) {
        self.init(titles: [first, second], selection: Binding { showSecond.wrappedValue ? 1 : 0 } set: { showSecond.wrappedValue = $0 == 1 })
    }
}

/// A quiet illustration of sound crossing the page, separate from live input meters.
struct SoundRibbon: View {
    var body: some View {
        Rectangle().fill(.white)
            .colorEffect(ShaderLibrary.soundRibbon(.boundingRect, .image(Image("RibbonPalette"))))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
