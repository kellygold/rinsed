import SwiftUI

/// The app's loading motion: water, in the colour of the site. Everything here is drawn, nothing is an asset.
enum Water {
    static let ice = Color(red: 0x84 / 255, green: 0xe4 / 255, blue: 1)
    static let deep = Color(red: 0.07, green: 0.42, blue: 0.66)
    /// The app's accent: the same water, deep enough for white text on top of it.
    static let accent = Color(red: 0.06, green: 0.56, blue: 0.80)
}

/// A page-shaped tank that fills as the document is read. `level` is 0…1. Two waves cross the surface, a few
/// bubbles rise, and the page number sits in the glass.
struct WaterTank: View {
    var level: Double
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shown: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { time in
            Canvas { ctx, size in
                let t = still ? 0 : time.date.timeIntervalSinceReferenceDate
                let page = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 14, style: .continuous)
                ctx.fill(page, with: .color(.white.opacity(0.06)))
                ctx.clip(to: page)
                let surface = size.height * (1 - CGFloat(0.06 + 0.9 * shown))
                func wave(_ phase: Double, _ height: CGFloat, _ length: CGFloat, _ lift: CGFloat) -> Path {
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: size.height))
                    var x: CGFloat = 0
                    while x <= size.width + 4 {
                        let y = surface + lift + sin(Double(x / length) + phase) * height + sin(Double(x / (length * 0.37)) - phase * 1.7) * height * 0.35
                        p.addLine(to: CGPoint(x: x, y: y)); x += 4
                    }
                    p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                    return p
                }
                ctx.fill(wave(t * 1.1, 5, 34, -3), with: .color(Water.ice.opacity(0.28)))
                ctx.fill(wave(-t * 1.6 + 2, 4, 23, 0), with: .linearGradient(Gradient(colors: [Water.ice.opacity(0.75), Water.deep.opacity(0.85)]),
                                                                             startPoint: CGPoint(x: 0, y: surface), endPoint: CGPoint(x: 0, y: size.height)))
                // bubbles: each has its own lane and pace, and pops at the surface
                for i in 0..<9 {
                    let seed = Double(i) * 12.9898
                    let lane = CGFloat((sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1).magnitude)
                    let pace = 0.18 + 0.12 * (cos(seed * 1.3) * 0.5 + 0.5)
                    let rise = CGFloat((t * pace + Double(i) * 0.37).truncatingRemainder(dividingBy: 1))
                    let y = size.height - rise * (size.height - surface)
                    guard y > surface + 6 else { continue }
                    let r = 1.5 + 2.5 * lane
                    let x = 10 + lane * (size.width - 20) + CGFloat(sin(t * 2 + seed)) * 3
                    ctx.stroke(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.5)), lineWidth: 0.8)
                }
                ctx.stroke(page, with: .color(.white.opacity(0.22)), lineWidth: 1)
            }
        }
        .onAppear { shown = level }
        .onChange(of: level) { withAnimation(.easeOut(duration: 0.6)) { shown = level } }
        .accessibilityElement().accessibilityLabel("Reading").accessibilityValue("\(Int(level * 100)) percent")
    }
}

/// Three drops falling in turn: the small "busy" mark, used where a spinner would be.
struct RinseDrops: View {
    var size: CGFloat = 16
    var color: Color = Water.ice
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { time in
            Canvas { ctx, box in
                let t = still ? 0.35 : time.date.timeIntervalSinceReferenceDate
                for i in 0..<3 {
                    let phase = (t * 1.25 + Double(i) * 0.33).truncatingRemainder(dividingBy: 1)
                    let fall = CGFloat(phase * phase)                       // speeds up as it falls
                    let x = box.width * (0.2 + 0.3 * CGFloat(i))
                    let w = box.width * 0.2, h = w * 1.45
                    let y = -h + fall * (box.height + h)
                    var drop = Path()
                    drop.move(to: CGPoint(x: x, y: y))
                    drop.addCurve(to: CGPoint(x: x, y: y + h), control1: CGPoint(x: x + w * 0.9, y: y + h * 0.55), control2: CGPoint(x: x + w * 0.8, y: y + h))
                    drop.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x - w * 0.8, y: y + h), control2: CGPoint(x: x - w * 0.9, y: y + h * 0.55))
                    ctx.fill(drop, with: .color(color.opacity(0.35 + 0.65 * (1 - phase))))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement().accessibilityLabel("Working")
    }
}

/// A thin channel that fills with water left to right, with a ripple on its leading edge. Stands in for a progress bar.
struct WaterBar: View {
    var value: Double
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { time in
            Canvas { ctx, size in
                let t = still ? 0 : time.date.timeIntervalSinceReferenceDate
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
                ctx.fill(track, with: .color(.white.opacity(0.12)))
                ctx.clip(to: track)
                let edge = size.width * CGFloat(min(max(value, 0), 1))
                var fill = Path()
                fill.move(to: .zero); fill.addLine(to: CGPoint(x: 0, y: size.height))
                var y = size.height
                while y >= 0 { fill.addLine(to: CGPoint(x: edge + CGFloat(sin(t * 5 + Double(y) * 0.9)) * 1.6, y: y)); y -= 1 }
                fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(Gradient(colors: [Water.deep, Water.ice]), startPoint: .zero, endPoint: CGPoint(x: max(edge, 1), y: 0)))
            }
        }
        .frame(height: 5)
        .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(value * 100)) percent")
    }
}
