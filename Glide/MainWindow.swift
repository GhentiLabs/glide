import AppKit
import GlideCore
import SwiftUI

struct MainWindow: View {
    enum Section: String { case home, meetings, learned, training }

    /// Stored so a toast's Open can land on a page.
    @AppStorage("mainSection") private var section: Section = .home

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(section: $section)
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 0.5).ignoresSafeArea()
            Group {
                switch section {
                case .home: HomeView()
                case .meetings: MeetingsView()
                case .learned: LearnedView()
                case .training: TrainingView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 520)
        .background(Tokens.canvas.ignoresSafeArea())
        .tint(Tokens.tint)
    }
}

/// The Caret and wordmark as in setup, the two pages, and the update and account cards at the bottom.
private struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Binding var section: MainWindow.Section

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                CaretMark(caret: Tokens.tintGraphic).frame(width: 17, height: 17)
                Text("Glide").font(.system(size: 16, weight: .semibold, design: .rounded))
            }
            .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 14)
            .accessibilityElement(children: .combine)
            NavItem(title: "Home", symbol: "house", selected: section == .home) { section = .home }
            NavItem(title: "Meetings", symbol: "person.2.wave.2", selected: section == .meetings) { section = .meetings }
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
            NavItem(title: "Learned", symbol: "sparkles", selected: section == .learned) { section = .learned }
            NavItem(title: "Training", symbol: "moon.stars", selected: section == .training) { section = .training }
            Spacer(minLength: 12)
            UpdateCard()
            PrivacyCard()
        }
        .padding(.horizontal, 10)
        .frame(width: 216)
        .background(Tokens.sidebar.ignoresSafeArea())
    }
}

/// A page in the sidebar; the current one sits on a card, like the content.
private struct NavItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 18)
                    .foregroundStyle(selected ? AnyShapeStyle(Tokens.tint) : AnyShapeStyle(.secondary))
                Text(title).font(.system(size: 14, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 37)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9)
                if selected {
                    shape.fill(Tokens.tint.opacity(0.11))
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

/// A section heading in Glide's rounded face, with room for one control on the right.
struct SectionTitle<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 18, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String) { self.init(title) { EmptyView() } }
}

/// Where a list will be: one quiet line in the serif italic Glide uses for status.
struct EmptyNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 15, design: .serif)).italic().foregroundStyle(.secondary)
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
        HStack(spacing: 10) {
            Button {
                app.open(account.user == nil ? "ghenti" : "settings")
            } label: {
                HStack(spacing: 10) {
                    if let user = account.user {
                        Text(String((user.name ?? user.email ?? "G").prefix(1)).uppercased())
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.background)
                            .frame(width: 26, height: 26).background(Circle().fill(.primary))
                    } else {
                        Image(systemName: "person.crop.circle").font(.system(size: 20)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.user.map { $0.name ?? $0.email ?? "Ghenti" } ?? "Ghenti").font(.callout.weight(.medium))
                            .lineLimit(1)
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(account.user == nil ? "Sign in with Ghenti" : "Ghenti settings")
            Spacer(minLength: 0)
            Button("Settings", systemImage: "gearshape") { app.open("settings") }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6).padding(.vertical, 14)
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""

    private var groups: [(day: Date, records: [DictationRecord])] {
        let matching = query.isEmpty ? app.store.records : app.store.records.filter {
            ($0.finalText ?? $0.refinedText).localizedCaseInsensitiveContains(query)
        }
        let calendar = Calendar.current
        var result: [(day: Date, records: [DictationRecord])] = []
        for record in matching {
            let day = calendar.startOfDay(for: record.time)
            if result.last?.day == day { result[result.count - 1].records.append(record) } else { result.append((day, [record])) }
        }
        return result
    }

    var body: some View {
        let groups = groups
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Headline()
                if !app.store.records.isEmpty { Stats(records: app.store.records) }
                GettingStarted()
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("History") { SearchPill(query: $query) }
                    if app.store.records.isEmpty {
                        EmptyNote("Hold fn in any app and speak. What you say shows up here.")
                    } else if groups.isEmpty {
                        EmptyNote("Nothing matches “\(query)”.")
                    }
                    ForEach(groups, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(Self.title(for: group.day)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            VStack(spacing: 0) {
                                ForEach(group.records) { record in
                                    HistoryRow(record: record)
                                    if record.id != group.records.last?.id { Divider().padding(.leading, 92) }
                                }
                            }
                            .card(padding: 6)
                        }
                    }
                }
            }
            .padding([.horizontal, .bottom], 28).padding(.top, 8)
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
                Keycap("fn", size: 20)
                if let lastApp = app.lastApp, let name = lastApp.localizedName {
                    Text("to dictate in")
                    if let icon = lastApp.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
                    Text(name)
                } else {
                    Text("to dictate")
                }
                Spacer()
            }
        }
        .font(.system(size: 24, weight: .semibold, design: .rounded))
        .lineLimit(1)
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

/// One figure in a row of them: a label, the number in Glide's rounded face, and its unit.
struct StatTile: View {
    let title: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A few first tasks that tick themselves off; the row leaves once they're all done.
private struct GettingStarted: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let tasks: [(symbol: String, title: String, detail: String, done: Bool)] = [
            ("mic", "Your first dictation", "Hold fn anywhere and speak.", !app.store.records.isEmpty),
            ("hand.tap", "Go hands-free", "Double-tap fn, then tap it again to finish.", app.usedHandsFree),
            ("clipboard", "Paste the last one", "Press ⌃⌘V to paste your last dictation again.", app.usedPasteLast),
        ]
        if tasks.contains(where: { !$0.done }) {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Getting started")
                HStack(alignment: .top, spacing: 12) {
                    ForEach(tasks, id: \.title) { task in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: task.symbol).foregroundStyle(task.done ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Tokens.tint))
                                Spacer()
                                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(task.done ? AnyShapeStyle(Tokens.tint) : AnyShapeStyle(.tertiary))
                            }
                            .font(.title3)
                            .frame(height: 24)
                            Group {
                                Text(task.title).font(.headline)
                                Text(task.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            .opacity(task.done ? 0.55 : 1)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .card(padding: 16)
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(task.done ? "Done" : "Not done")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .transition(.opacity)
        }
    }
}

struct SearchPill: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(width: 220)
        .background(Capsule().fill(.quaternary.opacity(0.6)))
    }
}

private struct HistoryRow: View {
    let record: DictationRecord
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    @State private var copied = false
    /// The text being edited; nil when the row is just showing.
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var text: String { record.finalText ?? record.refinedText }

    private var app: (name: String, icon: NSImage)? {
        guard let id = record.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), NSWorkspace.shared.icon(forFile: url.path))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(record.time, format: .dateTime.hour().minute())
                .monospacedDigit().foregroundStyle(.secondary).fixedSize().frame(width: 64, alignment: .leading)
            Group {
                if let app {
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
                    Text(EditMarks.text(for: record)).textSelection(.enabled)
                    // A score marking, as on the design page: how the edit was used.
                    if record.finalText != nil {
                        Text(record.diff.isEmpty ? "edited" : EditMarks.summary(for: record))
                            .font(.system(.caption, design: .serif)).italic().foregroundStyle(.secondary)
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
        .padding(.horizontal, 12).padding(.vertical, 10)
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
