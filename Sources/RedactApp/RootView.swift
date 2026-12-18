// The window's layout: backdrop, the empty state, and the three-column workspace.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

/// Deep water seen from below the surface: near-black ink, light coming down from the top left, and a few slow
/// bands of it across the dark. The colours are the site's. Drawn once and kept as a picture.
struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.035, green: 0.075, blue: 0.105), Color(red: 0.027, green: 0.110, blue: 0.170), Color(red: 0.024, green: 0.043, blue: 0.055)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 0.216, green: 0.443, blue: 0.549).opacity(0.55)).frame(width: 700).blur(radius: 180).offset(x: -380, y: -330)
            Circle().fill(Water.ice.opacity(0.10)).frame(width: 520).blur(radius: 170).offset(x: 440, y: 320)
            Canvas { ctx, size in
                // light bands, the way sun falls through moving water
                for i in 0..<5 {
                    var p = Path()
                    let y0 = size.height * (0.12 + 0.19 * CGFloat(i))
                    p.move(to: CGPoint(x: -40, y: y0))
                    var x: CGFloat = -40
                    while x <= size.width + 40 {
                        p.addLine(to: CGPoint(x: x, y: y0 + sin(x / 170 + CGFloat(i) * 1.9) * 26 + sin(x / 61 + CGFloat(i)) * 7 - x * 0.06))
                        x += 12
                    }
                    ctx.stroke(p, with: .color(Water.ice.opacity(0.05)), style: StrokeStyle(lineWidth: 34 - CGFloat(i) * 4, lineCap: .round))
                }
            }
            .blur(radius: 22)
        }
        .drawingGroup()  // rasterise once; the blurs are expensive to redraw under scrolling glass
        .ignoresSafeArea()
    }
}

struct RootView: View {
    @EnvironmentObject var s: AppState
    @State private var dropping = false
    var body: some View {
        ZStack {
            Backdrop()
            if s.docs.isEmpty { EmptyState(dropping: dropping) } else { Workspace(dropping: dropping) }
        }
        .preferredColorScheme(.dark)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { u, _ in
                    if let u { Task { @MainActor in s.add([u]) } }
                }
            }
            return true
        }
        .sheet(isPresented: $s.showPresets) { PresetsSheet().environmentObject(s) }
        .sheet(isPresented: $s.showSetup) { SetupSheet().environmentObject(s) }
        .onAppear { if s.needsSetup { s.showSetup = true } }
    }
}

struct EmptyState: View {
    @EnvironmentObject var s: AppState
    var dropping: Bool
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "eye.slash").font(.system(size: 44, weight: .light)).foregroundStyle(.white.opacity(0.9))
            Text("Drop PDFs to redact your details").font(.system(size: 26, weight: .semibold, design: .rounded))
            Text("One file or a whole folder's worth. Everything is read and redacted on this Mac.")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Choose PDFs…") { s.pickFiles() }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("My details") { s.showPresets = true }.controlSize(.large)
            }.padding(.top, 6)
        }
        .padding(54)
        .glass(34)
        .scaleEffect(dropping ? 1.03 : 1)
        .animation(.spring(duration: 0.3), value: dropping)
    }
}

struct Workspace: View {
    @EnvironmentObject var s: AppState
    var dropping: Bool
    var body: some View {
        HStack(spacing: 16) {
            DocRail(dropping: dropping).frame(width: 214)
            if let d = s.selected {
                VStack(spacing: 14) {
                    PageCanvas(doc: d).id(d.id)
                        .overlay(alignment: .bottom) { if s.promptBarAvailable { PromptBar().padding(.bottom, 10) } }
                    BottomBar(doc: d)
                }
                Sidebar(doc: d).frame(width: 318)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 34)
    }
}
