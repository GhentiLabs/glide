// Draw the DMG window's background, at 1x and 2x in one TIFF: an arrow between the icons and the app's ribbon below them.
// Finder's path bar and status bar each cover 28 pt at the bottom, so nothing is drawn below y 312 of the 368 pt a
// 400 pt window shows. Icon positions are in release.sh.
// Usage: swift scripts/make-installer.swift from the repo root.
import AppKit
import Metal

let size = CGSize(width: 600, height: 400), ribbon = CGRect(x: -20, y: 190, width: 640, height: 122)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func bitmap(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

let gpu = MTLCreateSystemDefaultDevice()!
let shader = try String(contentsOfFile: "Glide/SoundRibbon.metal", encoding: .utf8).replacingOccurrences(of: "[[ stitchable ]]", with: "") + """
vertex float4 corner(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
fragment half4 fill(float4 at [[position]], constant float4 &bounds [[buffer(0)]], constant float &scale [[buffer(1)]],
                    texture2d<half> palette [[texture(0)]]) {
    return soundRibbon(at.xy / scale, 1, bounds, palette);
}
"""
let library = try gpu.makeLibrary(source: shader, options: nil)
let pipeline = MTLRenderPipelineDescriptor()
pipeline.vertexFunction = library.makeFunction(name: "corner")
pipeline.fragmentFunction = library.makeFunction(name: "fill")
pipeline.colorAttachments[0].pixelFormat = .rgba8Unorm
let state = try gpu.makeRenderPipelineState(descriptor: pipeline)

func texture(_ width: Int, _ height: Int) -> MTLTexture {
    let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
    description.usage = [.renderTarget, .shaderRead]
    description.storageMode = .shared
    return gpu.makeTexture(descriptor: description)!
}

let art = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: "Glide/Assets.xcassets/RibbonPalette.imageset/Light.png")))!.cgImage!
let colors = bitmap(art.width, art.height)
colors.draw(art, in: CGRect(x: 0, y: 0, width: art.width, height: art.height))
let palette = texture(art.width, art.height)
palette.replace(region: MTLRegionMake2D(0, 0, art.width, art.height), mipmapLevel: 0, withBytes: colors.data!, bytesPerRow: colors.bytesPerRow)

func drawRibbon(scale: Int) -> CGImage {
    let page = bitmap(Int(size.width) * scale, Int(size.height) * scale), target = texture(page.width, page.height)
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    var bounds = SIMD4<Float>(Float(ribbon.minX), Float(ribbon.minY), Float(ribbon.width), Float(ribbon.height)), points = Float(scale)
    let commands = gpu.makeCommandQueue()!.makeCommandBuffer()!, encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
    encoder.setRenderPipelineState(state)
    encoder.setFragmentBytes(&bounds, length: 16, index: 0)
    encoder.setFragmentBytes(&points, length: 4, index: 1)
    encoder.setFragmentTexture(palette, index: 0)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    target.getBytes(page.data!, bytesPerRow: page.bytesPerRow, from: MTLRegionMake2D(0, 0, page.width, page.height), mipmapLevel: 0)
    return page.makeImage()!
}

let arrow = CGMutablePath()
arrow.move(to: CGPoint(x: 214, y: 98))
arrow.addCurve(to: CGPoint(x: 257, y: 132), control1: CGPoint(x: 222.5, y: 120), control2: CGPoint(x: 239, y: 132))
arrow.addCurve(to: CGPoint(x: 309.5, y: 84), control1: CGPoint(x: 290, y: 132), control2: CGPoint(x: 309.5, y: 105))
arrow.addCurve(to: CGPoint(x: 299.5, y: 69.5), control1: CGPoint(x: 309.5, y: 74), control2: CGPoint(x: 305.5, y: 69.5))
arrow.addCurve(to: CGPoint(x: 283, y: 91.5), control1: CGPoint(x: 290, y: 69.5), control2: CGPoint(x: 283, y: 80))
arrow.addCurve(to: CGPoint(x: 320, y: 119.5), control1: CGPoint(x: 283, y: 108), control2: CGPoint(x: 296, y: 119.5))
arrow.addCurve(to: CGPoint(x: 385.5, y: 94.5), control1: CGPoint(x: 341, y: 119.5), control2: CGPoint(x: 362.5, y: 109))
arrow.move(to: CGPoint(x: 353, y: 90))
arrow.addCurve(to: CGPoint(x: 385.5, y: 94.5), control1: CGPoint(x: 364, y: 89), control2: CGPoint(x: 375, y: 92))
arrow.addCurve(to: CGPoint(x: 370, y: 121), control1: CGPoint(x: 379, y: 104), control2: CGPoint(x: 373, y: 112))

let reps = [1, 2].map { scale in
    let page = bitmap(Int(size.width) * scale, Int(size.height) * scale)
    page.setFillColor(.white)
    page.fill(CGRect(x: 0, y: 0, width: page.width, height: page.height))
    page.draw(drawRibbon(scale: scale), in: CGRect(x: 0, y: 0, width: page.width, height: page.height))
    page.translateBy(x: 0, y: CGFloat(page.height))
    page.scaleBy(x: CGFloat(scale), y: CGFloat(-scale))
    page.addPath(arrow)
    page.setStrokeColor(CGColor(srgbRed: 0.949, green: 0.318, blue: 0.094, alpha: 1))
    page.setLineWidth(4.8)
    page.setLineCap(.round)
    page.setLineJoin(.round)
    page.strokePath()
    let rep = NSBitmapImageRep(cgImage: page.makeImage()!)
    rep.size = size
    return rep
}
try NSBitmapImageRep.representationOfImageReps(in: reps, using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!
    .write(to: URL(fileURLWithPath: "scripts/installer.tiff"))
