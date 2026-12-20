import AppKit
// frame <window capture.png> <out.png> : puts a capture of the app's window on a 2880×1800 backdrop, the size the
// Mac App Store takes, with no transparency (the store refuses screenshots that have any).
let a = CommandLine.arguments
if a.count == 3, a[1] == "--window", let pid = Int32(a[2]) {   // frame --window <pid> : the number of that app's widest window
    let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    func width(_ w: [String: Any]) -> Double { (w[kCGWindowBounds as String] as? [String: Double])?["Width"] ?? 0 }
    let mine = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    guard let w = mine.max(by: { width($0) < width($1) }), let n = w[kCGWindowNumber as String] else { exit(1) }
    print(n); exit(0)
}
guard a.count == 3, let src = NSImage(contentsOfFile: a[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("usage: frame in.png out.png"); exit(2) }
let W = 2880, H = 1800
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colours = [CGColor(red: 0.07, green: 0.15, blue: 0.21, alpha: 1), CGColor(red: 0.02, green: 0.04, blue: 0.06, alpha: 1)] as CFArray
ctx.drawLinearGradient(CGGradient(colorsSpace: ctx.colorSpace, colors: colours, locations: [0, 1])!, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
let scale = min(Double(W) * 0.9 / Double(src.width), Double(H) * 0.9 / Double(src.height))
let w = Double(src.width) * scale, h = Double(src.height) * scale
let box = CGRect(x: (Double(W) - w) / 2, y: (Double(H) - h) / 2, width: w, height: h)
ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 70, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
ctx.interpolationQuality = .high
ctx.draw(src, in: box)
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
