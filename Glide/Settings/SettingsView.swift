import GlideCore
import SwiftUI

struct SettingsView: View {
    enum Tab: Int, CaseIterable {
        case dictation, privacy, general

        var title: String {
            switch self {
            case .dictation: "Dictation"
            case .privacy: "Privacy"
            case .general: "General"
            }
        }
    }

    /// Stored so the account in the sidebar can open its own tab.
    @AppStorage("settingsTab") private var tab = Tab.dictation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    PageHeading(title: "Settings")
                    PageTabs(titles: Tab.allCases.map(\.title), selection: Binding { tab.rawValue } set: { tab = Tab(rawValue: $0) ?? .dictation })
                }
                switch tab {
                case .dictation:
                    CleanupSettings()
                    InputSettings()
                    StyleSettings()
                    TextSettings()
                case .privacy:
                    LearningSettings()
                    SharingSettings()
                case .general:
                    GhentiSettings()
                    AppSettings()
                }
            }
            .pageInsets().frame(maxWidth: Tokens.contentWidth).frame(maxWidth: .infinity)
        }
    }
}

// MARK: Rows

/// A titled card, with a line between its rows.
struct SettingsGroup<Rows: View>: View {
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title)
            VStack(spacing: 0) {
                Group(subviews: rows) { rows in
                    ForEach(rows) { row in
                        row.padding(.horizontal, 18).padding(.vertical, 13)
                        if row.id != rows.last?.id { Divider().padding(.horizontal, 18) }
                    }
                }
            }
            .card(padding: 0)
        }
    }
}

/// What a setting is on the left, its control on the right edge.
struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let detail { Text(detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control.fixedSize()
        }
        .frame(minHeight: 24)
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) { Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
}

/// The mark on the picked one of several.
struct RadioMark: View {
    let on: Bool

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 16, weight: on ? .regular : .light))
            .foregroundStyle(on ? Tokens.tint : Tokens.muted.opacity(0.6))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}
