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

/// The Caret mark: three voice bars meeting a text caret, on a 64-unit grid.
public struct CaretMark: View {
    /// Colour of the caret; the bars use the foreground style.
    var caret: Color?

    public init(caret: Color? = nil) { self.caret = caret }

    public var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 64
            func pill(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Path {
                Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: w * s / 2)
            }
            var bars = pill(8.5, 24, 8, 16)
            bars.addPath(pill(21.5, 11, 8, 42))
            bars.addPath(pill(34.5, 19, 8, 26))
            ctx.fill(bars, with: .foreground)
            let caretPath = pill(50, 8, 5.5, 48)
            if let caret { ctx.fill(caretPath, with: .color(caret)) } else { ctx.fill(caretPath, with: .foreground) }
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
