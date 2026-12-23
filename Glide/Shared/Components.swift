import AppKit
import GlideCore
import SwiftUI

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

extension View {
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
