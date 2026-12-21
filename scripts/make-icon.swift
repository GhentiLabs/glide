// Generate the two full-bleed layers. Icon Composer supplies the mask and shadow.
// CaretMark in GlideCore and services/api's share.html draw the same wave and cursor.
// Usage: swift scripts/make-icon.swift from the repo root.
import AppKit

let canvas = 1024.0
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func context() -> CGContext {
    CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

// Turns stay wider than the stroke, so the inside of each one is round and open at small sizes.
let wave = CGMutablePath()
wave.move(to: CGPoint(x: 188, y: 512))
wave.addCurve(to: CGPoint(x: 332, y: 808), control1: CGPoint(x: 300, y: 512), control2: CGPoint(x: 220, y: 808))
wave.addCurve(to: CGPoint(x: 496, y: 216), control1: CGPoint(x: 480, y: 808), control2: CGPoint(x: 348, y: 216))
wave.addCurve(to: CGPoint(x: 652, y: 512), control1: CGPoint(x: 616, y: 216), control2: CGPoint(x: 532, y: 512))
let stroke = wave.copy(strokingWithWidth: 90, lineCap: .round, lineJoin: .round, miterLimit: 1)
// One whole pixel wide at 16 px, so the cursor stays sharp there.
let cursor = CGPath(roundedRect: CGRect(x: 768, y: 224, width: 64, height: 576), cornerWidth: 32, cornerHeight: 32, transform: nil)

let dir = URL(fileURLWithPath: "Glide/GlideRibbon.icon/Assets")
for dark in [false, true] {
    let colors: [UInt32] = dark ? [0x6965FF, 0xC065FF, 0xFF4F80, 0xFF6231, 0xFFB347]
                                : [0x4B3BF0, 0x9A3FF2, 0xF02C74, 0xF7501A, 0xF9950E]
    let spectrum = CGGradient(colorsSpace: srgb, colors: colors.map { color($0) } as CFArray, locations: [0, 0.28, 0.55, 0.78, 1])!
    let ribbon = context()
    ribbon.addPath(stroke)
    ribbon.clip()
    ribbon.drawLinearGradient(spectrum, start: CGPoint(x: 143, y: 512), end: CGPoint(x: 697, y: 552),
                              options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let art = ribbon.makeImage()!

    let ctx = context()
    // The glow is the wave itself, blurred, so each part glows in its own colour.
    let glow = CIImage(cgImage: art).applyingGaussianBlur(sigma: 34)
    ctx.setAlpha(dark ? 0.5 : 0.28)
    ctx.draw(CIContext().createCGImage(glow, from: CGRect(x: 0, y: 0, width: canvas, height: canvas))!,
             in: CGRect(x: 0, y: dark ? 0 : -18, width: canvas, height: canvas))
    ctx.setAlpha(1)
    ctx.draw(art, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))
    ctx.addPath(cursor)
    ctx.setFillColor(color(dark ? 0xFFF5DA : 0x292435))
    ctx.fillPath()
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: dir.appendingPathComponent(dark ? "Dark.png" : "Light.png"))
}
