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
            if app.calls.meeting != nil {
                Button { app.calls.toggleMeetingPause() } label: {
                    HStack(spacing: 8) {
                        Circle().fill(app.calls.meetingPaused ? .orange : .red).frame(width: 7, height: 7)
                        Text(app.calls.meetingPaused ? "Paused" : "Recording")
                        Spacer()
                        Image(systemName: app.calls.meetingPaused ? "play.fill" : "pause.fill")
                    }
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.leading, 38).padding(.trailing, 12).frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(app.calls.meetingPaused ? "Resume meeting" : "Pause meeting")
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
