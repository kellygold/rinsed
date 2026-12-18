import AppKit
// Draws the app icon (Pip, the site's mark, on a deep-water tile) at every size macOS wants and writes AppIcon.iconset.
// usage: swift scripts/make-icon.swift <output folder>   then   iconutil -c icns <folder>/AppIcon.iconset
let out = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func pip(in ctx: CGContext, box: CGRect) {
    // the mark is drawn on a 64-unit grid with y pointing down, as in design/rinsed/homepage/pip.svg
    ctx.saveGState()
    ctx.translateBy(x: box.minX, y: box.maxY); ctx.scaleBy(x: box.width / 64, y: -box.height / 64)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 10, y: 28)); p.addCurve(to: CGPoint(x: 49, y: 3), control1: CGPoint(x: 12, y: 18), control2: CGPoint(x: 25, y: 11))
    p.addCurve(to: CGPoint(x: 54, y: 28), control1: CGPoint(x: 42, y: 14), control2: CGPoint(x: 51, y: 19)); p.closeSubpath()
    p.move(to: CGPoint(x: 9, y: 41)); p.addLine(to: CGPoint(x: 55, y: 41))
    p.addCurve(to: CGPoint(x: 9, y: 41), control1: CGPoint(x: 50, y: 69), control2: CGPoint(x: 14, y: 69)); p.closeSubpath()
    for (x, y, r) in [(14.0, 6.0, 4.0), (23, 9, 2.4), (24, 34.5, 3.8), (40, 34.5, 3.8)] { p.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
    ctx.addPath(p); ctx.setFillColor(CGColor(red: 0.953, green: 0.973, blue: 0.988, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
}

func icon(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Apple's grid: an 824-point tile on a 1024 canvas, corners at about 22.4% of its width, with a soft shadow below
    let tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.2237, cornerHeight: tile.width * 0.2237, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape); ctx.setFillColor(CGColor(red: 0.03, green: 0.08, blue: 0.11, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(shape); ctx.clip()
    let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let water = CGGradient(colorsSpace: rgb, colors: [CGColor(red: 0.07, green: 0.20, blue: 0.27, alpha: 1), CGColor(red: 0.03, green: 0.09, blue: 0.13, alpha: 1), CGColor(red: 0.02, green: 0.04, blue: 0.06, alpha: 1)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawRadialGradient(water, startCenter: CGPoint(x: tile.midX, y: tile.maxY), startRadius: 0, endCenter: CGPoint(x: tile.midX, y: tile.midY), endRadius: tile.width * 0.95, options: [.drawsAfterEndLocation])
    let m = tile.width * 0.56
    pip(in: ctx, box: CGRect(x: tile.midX - m / 2, y: tile.midY - m / 2 - tile.width * 0.01, width: m, height: m))
    // a thin light rim along the top edge, the way glass catches it
    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: s * 0.002, dy: s * 0.002), cornerWidth: tile.width * 0.2237, cornerHeight: tile.width * 0.2237, transform: nil))
    ctx.setStrokeColor(CGColor(red: 0.52, green: 0.89, blue: 1, alpha: 0.18)); ctx.setLineWidth(max(1, s * 0.004)); ctx.strokePath()
    ctx.restoreGState()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try icon(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
