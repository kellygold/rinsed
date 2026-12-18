import AppKit
// Builds the app icon from the rendered glass Pip (assets/icon-art.png, a tile on black): finds the tile, cuts it to
// Apple's rounded shape on a clear canvas, and writes the large sizes. The 16 and 32 point sizes stay the flat mark
// from make-icon.swift, which is what reads at that size.
// usage: swift scripts/make-icon-art.swift assets/icon-art.png <folder holding AppIcon.iconset>
let src = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!.cgImage!
let out = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("AppIcon.iconset")
let w = src.width, h = src.height
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let probe = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
probe.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
let px = probe.data!.assumingMemoryBound(to: UInt8.self)
func lit(_ x: Int, _ y: Int) -> Bool { let i = (y * w + x) * 4; return Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2]) > 36 }
var x0 = w, x1 = 0, y0 = h, y1 = 0
for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: w, by: 2) where lit(x, y) { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
let side = CGFloat(max(x1 - x0, y1 - y0)), cx = CGFloat(x0 + x1) / 2, cy = CGFloat(y0 + y1) / 2
print("tile", x0, x1, y0, y1)
func icon(_ n: Int) -> Data {
    let s = CGFloat(n)
    let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.2237, cornerHeight: tile.width * 0.2237, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.4))
    ctx.addPath(shape); ctx.setFillColor(CGColor(red: 0.01, green: 0.03, blue: 0.07, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape); ctx.clip()
    // a touch over-size, so the picture's own rim and corner sit just outside the cut
    let k = tile.width / side * 1.03
    ctx.draw(src, in: CGRect(x: tile.midX - cx * k, y: tile.midY - (CGFloat(h) - cy) * k, width: CGFloat(w) * k, height: CGFloat(h) * k))
    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: s * 0.002, dy: s * 0.002), cornerWidth: tile.width * 0.2237, cornerHeight: tile.width * 0.2237, transform: nil))
    ctx.setStrokeColor(CGColor(red: 0.52, green: 0.89, blue: 1, alpha: 0.28)); ctx.setLineWidth(max(1, s * 0.004)); ctx.strokePath()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}
for (name, n) in [("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try icon(n).write(to: out.appendingPathComponent("icon_\(name).png"))
}
