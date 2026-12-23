import SwiftUI

/// Glide's design tokens. Tint is Ember until the owner picks another.
public enum Tokens {
    public static let tint = Color(light: 0xCF4310, dark: 0xFF7A3D)
    /// For marks and strokes, where the fill value reads too dark.
    public static let tintGraphic = Color(light: 0xF2551B, dark: 0xFF7A3D)
    public static let iconTop = Color(hex: 0xFF9254)
    public static let iconBottom = Color(hex: 0xEC4A12)
    /// The bar is dark glass in both appearances.
    public static let barGlass = Color(red: 24 / 255, green: 23 / 255, blue: 22 / 255).opacity(0.88)
    /// The one spring every Glide motion uses.
    public static let spring = Animation.spring(response: 0.3, dampingFraction: 0.8)
    public static let popupRadius: CGFloat = 14
    public static let levelAttack: Double = 0.06
    public static let levelRelease: Double = 0.2
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    public init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(Color(hex: hex))
        })
    }
}

/// The logo without its tile: a voice wave meeting a text cursor. Same shape as scripts/make-icon.swift, on its 1024-unit grid.
public struct CaretMark: View {
    /// The logo's colours for dark glass, instead of the foreground style.
    var colored: Bool

    public init(colored: Bool = false) { self.colored = colored }

    public var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 800
            ctx.scaleBy(x: s, y: s)
            ctx.translateBy(x: -88, y: -112)
            var wave = Path()
            wave.move(to: CGPoint(x: 188, y: 512))
            wave.addCurve(to: CGPoint(x: 332, y: 216), control1: CGPoint(x: 300, y: 512), control2: CGPoint(x: 220, y: 216))
            wave.addCurve(to: CGPoint(x: 496, y: 808), control1: CGPoint(x: 480, y: 216), control2: CGPoint(x: 348, y: 808))
            wave.addCurve(to: CGPoint(x: 652, y: 512), control1: CGPoint(x: 616, y: 808), control2: CGPoint(x: 532, y: 512))
            let spectrum = Gradient(colors: [0x6965FF, 0xC065FF, 0xFF4F80, 0xFF6231, 0xFFB347].map { Color(hex: $0) })
            ctx.stroke(
                wave,
                with: colored ? .linearGradient(spectrum, startPoint: CGPoint(x: 143, y: 0), endPoint: CGPoint(x: 697, y: 0)) : .foreground,
                style: StrokeStyle(lineWidth: 90, lineCap: .round))
            ctx.fill(
                Path(roundedRect: CGRect(x: 768, y: 224, width: 64, height: 576), cornerRadius: 32),
                with: colored ? .color(Color(hex: 0xFFF5DA)) : .foreground)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Glide")
    }
}

/// A key drawn as a slightly raised cap. Takes the surrounding foreground colour, so it works on the bar and in windows.
public struct Keycap: View {
    let key: String
    var size: CGFloat

    public init(_ key: String, size: CGFloat = 12) {
        self.key = key
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.45)
        Text(key).font(.system(size: size, weight: .semibold, design: .rounded))
            .padding(.horizontal, size * 0.55).padding(.vertical, size * 0.18)
            .background(shape.fill(.foreground.opacity(0.13)))
            .overlay(shape.strokeBorder(.foreground.opacity(0.2), lineWidth: 0.5))
            .background(shape.fill(.foreground.opacity(0.12)).offset(y: size * 0.12))
            .fixedSize()
    }
}

/// Window surfaces: a warm canvas with content in raised cards.
extension Tokens {
    public static let canvas = Color(light: 0xFFFFFF, dark: 0x1D1D21)
    /// A shade deeper than the canvas, so the sidebar reads as the frame around the page.
    public static let sidebar = Color(light: 0xF5F3EF, dark: 0x151519)
    public static let cardFill = Color(light: 0xFFFFFF, dark: 0x25252B)
    public static let ink = Color(light: 0x2B2930, dark: 0xF1F1F4)
    public static let muted = Color(light: 0x6E6865, dark: 0xB0B0BA)
    public static let well = Color(light: 0xF6F4F1, dark: 0x2C2C32)
    /// What sits on a well: the picked tab, a key.
    public static let raised = Color(light: 0xFFFFFF, dark: 0x46464E)
    public static let rule = Color(light: 0xEAE6E0, dark: 0x38383F)
    public static let cardRadius: CGFloat = 16
    /// Page content stops widening here, so lines stay readable.
    public static let contentWidth: CGFloat = 860
}

extension View {
    /// A raised card with a hairline edge; the one container windows use.
    public func card(padding: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.cardRadius)
        return self.padding(padding)
            .background(shape.fill(Tokens.cardFill))
            .overlay(shape.strokeBorder(Tokens.rule, lineWidth: 0.8))
    }
}
