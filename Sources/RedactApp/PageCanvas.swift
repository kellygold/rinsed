// The page in the middle: the boxes over it, drag-to-select, and the bar under it.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Page

struct FindingBox: View {
    let f: Finding
    let frame: CGRect
    let original: Bool
    let tap: () -> Void
    @State private var hover = false
    var body: some View {
        let c = KindStyle.of(f.kind).color
        let solid = f.enabled && !original
        RoundedRectangle(cornerRadius: 2.5)
            // (hovering must not let the text show through: the redacted view is what gets shared on a call)
            .fill(solid ? Color(white: hover ? 0.22 : 0) : c.opacity(f.enabled ? 0.16 : 0.12))
            .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(c.opacity(0.9), style: StrokeStyle(lineWidth: f.enabled ? 1 : 1.3, dash: f.enabled ? [] : [3, 2])))
            .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
            .onHover { hover = $0 }
            .onTapGesture(perform: tap)
            .help("\(KindStyle.of(f.kind).title): click to \(f.enabled ? "leave visible" : "hide")")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(KindStyle.of(f.kind).title) on the page, \(f.enabled ? "hidden" : "visible")")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: f.enabled ? "Leave visible" : "Hide", tap)
            .accessibilityAction(.default, tap)
    }
}

/// Every page of the document in one vertical scroll. The page counter, the arrows and "Go to page" all follow it.
struct PageCanvas: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var doc: Doc
    @State private var visible: Int?
    var body: some View {
        GeometryReader { geo in
            if !doc.pageSizes.isEmpty {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 18) {
                        ForEach(doc.pageSizes.indices, id: \.self) { i in
                            let size = doc.pageSizes[i]
                            // one whole page fits the window; a longer document scrolls page after page
                            let k = min(geo.size.width / size.width, (geo.size.height - (doc.pageSizes.count > 1 ? 26 : 0)) / size.height)
                            PageView(doc: doc, index: i, size: size, k: k)
                                .frame(maxWidth: .infinity)
                                .id(i)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, doc.pageSizes.count > 1 ? 40 : 0)
                }
                .scrollPosition(id: $visible, anchor: .top)
                .scrollIndicators(doc.pageSizes.count > 1 ? .visible : .never)
                .onAppear { visible = doc.page }
                .onChange(of: visible) { if let v = visible, v != doc.page { doc.page = v } }
                .onChange(of: doc.page) { if visible != doc.page { withAnimation(.easeInOut(duration: 0.25)) { visible = doc.page } } }
            } else if case .reading(let f) = doc.status {
                VStack(spacing: 18) {
                    WaterTank(level: f).frame(width: 170, height: 220)
                    Text("Rinsing page \(min(doc.pagesDone + 1, doc.pageCount)) of \(doc.pageCount)").font(.headline).monospacedDigit()
                    Text("Each page is read three ways: text, form fields, and the pixels").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// One page: the image, the boxes on it, and drag-to-select.
struct PageView: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var doc: Doc
    let index: Int
    let size: CGSize
    let k: CGFloat
    @State private var drag: CGRect?        // while dragging (view space)
    @State private var selected: CGRect?    // after the drag, waiting for a choice (view space)
    @State private var image: CGImage?      // drawn when the page comes into view; let go when it leaves
    var body: some View {
        let toPage: (CGRect) -> CGRect = { CGRect(x: $0.minX / k, y: size.height - $0.maxY / k, width: $0.width / k, height: $0.height / k) }
        ZStack(alignment: .topLeading) {
            Group {
                if let image { Image(decorative: image, scale: 1).resizable() } else { Color.white }
            }
            .frame(width: size.width * k, height: size.height * k)
            .onTapGesture { selected = nil }
            .task(id: index) { image = await doc.images.image(index) }
            .onDisappear { image = nil }
            ForEach(doc.findings.filter { $0.page == index }) { f in
                // one box per line of the item; a click on any of them switches the whole item
                ForEach(Array(f.boxes.enumerated()), id: \.offset) { _, r in
                    FindingBox(f: f,
                               frame: CGRect(x: r.minX * k, y: (size.height - r.maxY) * k, width: r.width * k, height: r.height * k),
                               original: s.showOriginal) { doc.toggle(f.id) }
                }
            }
            if let d = drag ?? selected {
                RoundedRectangle(cornerRadius: 3).fill(Water.accent.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Water.accent.opacity(0.9), lineWidth: 1))
                    .frame(width: d.width, height: d.height).offset(x: d.minX, y: d.minY).allowsHitTesting(false)
            }
            if let sel = selected {
                let info = doc.selection(toPage(sel), on: index)
                SelectionActions(hidden: info.hidden.count, shown: info.shown.count, hasText: !info.lines.isEmpty,
                                 redact: { doc.redact(toPage(sel), on: index); selected = nil },
                                 show: { doc.set(info.hidden, enabled: false); selected = nil },
                                 cancel: { selected = nil })
                    .fixedSize()
                    .offset(x: max(4, min(sel.minX, size.width * k - 300)), y: sel.maxY + 8 > size.height * k - 44 ? max(4, sel.minY - 46) : sel.maxY + 8)
            }
        }
        .frame(width: size.width * k, height: size.height * k)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        .gesture(DragGesture(minimumDistance: 5).onChanged { g in
            selected = nil
            drag = CGRect(x: min(g.startLocation.x, g.location.x), y: min(g.startLocation.y, g.location.y),
                          width: abs(g.location.x - g.startLocation.x), height: abs(g.location.y - g.startLocation.y))
        }.onEnded { _ in
            if let d = drag, d.width > 4, d.height > 4 { selected = d }
            drag = nil
        })
    }
}

/// The small bar that appears under a selection: what you can do with what you just selected.
struct SelectionActions: View {
    let hidden: Int, shown: Int, hasText: Bool
    let redact: () -> Void, show: () -> Void, cancel: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Button(action: redact) { Label(hasText ? "Redact selection" : "Redact area", systemImage: "eye.slash") }
                .buttonStyle(.borderedProminent)
            if hidden > 0 {
                Button(action: show) { Label("Unredact \(hidden) here", systemImage: "eye") }
            }
            Button(action: cancel) { Image(systemName: "xmark") }.buttonStyle(.plain).padding(.horizontal, 4)
        }
        .controlSize(.small)
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.2)))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

struct BottomBar: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var doc: Doc
    var body: some View {
        HStack(spacing: 14) {
            Picker("", selection: $s.showOriginal) {
                Label("Original", systemImage: "eye").tag(true)
                Label("Redacted", systemImage: "eye.slash").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Peek at the untouched page. The export is always redacted.")
            Button("") { s.showOriginal.toggle() }.keyboardShortcut("e", modifiers: .command).opacity(0).frame(width: 0, height: 0)
            Spacer()
            if doc.pageSizes.count > 1 {
                Button { doc.page = max(0, doc.page - 1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain).disabled(doc.page == 0).accessibilityLabel("Previous page")
                Text("Page \(doc.page + 1) of \(doc.pageSizes.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Button { doc.page = min(doc.pageSizes.count - 1, doc.page + 1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain).disabled(doc.page >= doc.pageSizes.count - 1).accessibilityLabel("Next page")
            }
            Spacer()
            status
            HStack(spacing: 0) {
                Button { s.export(doc) } label: {
                    Label("Export", systemImage: "square.and.arrow.down").font(.body.weight(.medium))
                        .padding(.leading, 14).padding(.trailing, s.docs.count > 1 ? 10 : 14).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if s.docs.count > 1 {
                    Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 18)
                    GlassMenu(sections: [GlassMenuSection(items: [
                        GlassMenuItem(title: "Export this document…", icon: "doc") { s.export(doc) },
                        GlassMenuItem(title: "Export all \(s.docs.count) to a folder…", icon: "square.and.arrow.down.on.square") { s.exportAll() },
                    ])], edge: .top) {
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 10)
                    }
                }
            }
            .foregroundStyle(.white)
            .background(Capsule().fill(Water.accent))
            .opacity(doc.canExport ? 1 : 0.5)
            .disabled(!doc.canExport)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glass(20)
    }

    @ViewBuilder var status: some View {
        switch doc.status {
        case .reading: Text("Rinsing…").foregroundStyle(.secondary)
        case .exporting: Label("Exporting and checking…", systemImage: "hourglass").foregroundStyle(.secondary)
        case .exported(_, let left, let checked):
            if !checked { Label("Saved, but the file could not be read back to check it. Open it and look before sharing.", systemImage: "questionmark.circle.fill").foregroundStyle(.orange) }
            else if left == 0 { Label("Saved and read back: nothing readable under the \(doc.hiddenCount) boxes", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                .help("The saved file was read again from its pixels. No text is readable under any box, and none of your saved details or the number patterns (SSN, card, phone and so on) show anywhere else, apart from what you chose to leave visible. It cannot know about things that were never found.") }
            else { Label("\(left) still readable in the saved file", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        case .failed: Label(doc.problem ?? "Couldn't read this file", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .ready:
            if let problem = doc.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            else { Text("\(doc.hiddenCount) of \(doc.findings.count) hidden").foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}
