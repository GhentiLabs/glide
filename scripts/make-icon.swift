// Generate the two full-bleed layers. Icon Composer supplies the mask and shadow.
// Usage: swift scripts/make-icon.swift from the repo root.
import AppKit

let canvas = 1024.0

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
}

let left = CGPoint(x: 225, y: 490), right = CGPoint(x: 784, y: 540)
let ribbon = CGMutablePath()
ribbon.move(to: CGPoint(x: 259, y: 547))
ribbon.addLine(to: CGPoint(x: 259, y: 479))
ribbon.addCurve(to: CGPoint(x: 361, y: 653), control1: CGPoint(x: 259, y: 323), control2: CGPoint(x: 338, y: 493))
ribbon.addCurve(to: CGPoint(x: 460, y: 497), control1: CGPoint(x: 397, y: 885), control2: CGPoint(x: 452, y: 713))
ribbon.addCurve(to: CGPoint(x: 558, y: 436), control1: CGPoint(x: 469, y: 270), control2: CGPoint(x: 516, y: 217))
ribbon.addCurve(to: CGPoint(x: 637, y: 499), control1: CGPoint(x: 594, y: 619), control2: CGPoint(x: 637, y: 651))

// Keep the halo inside the icon, under the foreground stroke.
let stroke = ribbon.copy(strokingWithWidth: 76, lineCap: .round, lineJoin: .round, miterLimit: 1)
let dir = URL(fileURLWithPath: "Glide/GlideRibbon.icon/Assets")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for dark in [false, true] {
    let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let colors: [UInt32] = dark ? [0x6965FF, 0xC577FF, 0xFF587A, 0xFF6231, 0xFFBD57]
                                : [0x483BDC, 0x9546EC, 0xED306C, 0xF04A17, 0xED8A0B]
    let spectrum = gradient(colors.map { color($0) })
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1024 / 824, y: 1024 / 824)
    ctx.translateBy(x: -512, y: -524)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 75, color: color(0xEC524C, dark ? 0.4 : 0.15))
    ctx.addPath(stroke)
    ctx.setFillColor(color(0xF8554F))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(stroke)
    ctx.clip()
    ctx.drawLinearGradient(spectrum, start: left, end: right, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.drawLinearGradient(gradient([color(0xFFFFFF, 0.33), color(0xFFFFFF, 0)]),
                           start: CGPoint(x: 0, y: 770), end: CGPoint(x: 0, y: 445), options: [.drawsBeforeStartLocation])
    ctx.restoreGState()
    ctx.addPath(CGPath(roundedRect: CGRect(x: 721, y: 297, width: 58, height: 453), cornerWidth: 29, cornerHeight: 29, transform: nil))
    ctx.setFillColor(color(dark ? 0xFFF5DA : 0x292435))
    ctx.fillPath()
    let bitmap = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    let filename = dark ? "Dark.png" : "Light.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(filename))
}
