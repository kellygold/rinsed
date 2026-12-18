// The left rail: open documents, and the rows for details, processing and settings.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Documents rail

struct DocRail: View {
    @EnvironmentObject var s: AppState
    var dropping: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Documents").font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("\(s.docs.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button { s.pickFiles() } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Add PDFs (⌘O)").accessibilityLabel("Add PDFs")
            }.padding(.horizontal, 14).padding(.vertical, 13)
            if let progress = s.progress {
                HStack(spacing: 7) {
                    Text(progress).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 14).padding(.bottom, 10)
            }
            Divider().opacity(0.4)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(s.docs) { d in DocRow(doc: d, selected: d.id == s.selectedID) }
                }.padding(8)
            }
            Divider().opacity(0.4)
            RailFooter()
        }
        .glass(24)
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Water.accent.opacity(dropping ? 0.9 : 0), lineWidth: 2))
    }
}

/// The rail's footer is status, not actions: who can see your details, and how documents are processed.
struct RailFooter: View {
    @EnvironmentObject var s: AppState
    @State private var showPipeline = false
    var body: some View {
        VStack(spacing: 2) {
            if showPipeline {
                VStack(alignment: .leading, spacing: 10) {
                    Stage(number: 1, title: "Read", detail: "Gets the words off each page, including scans and photos.")
                    VStack(alignment: .leading, spacing: 5) {
                        Stage(number: 2, title: "Find", detail: "Three finders look for sensitive text:")
                        Finder(on: true, text: "Number shapes (SSNs, phones, emails)")
                        Finder(on: s.detailsInUse, text: s.detailsInUse ? "Your saved details" : "Your saved details (locked)")
                        Finder(on: s.model == .ready, text: s.model == .ready ? "AI model, for names and addresses" : "AI model (not installed)")
                    }
                    Stage(number: 3, title: "Check", detail: "After export, re-reads the saved file to confirm nothing shows.")
                    HStack {
                        Label("Everything runs on this Mac.", systemImage: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Button("Settings…") { s.showSetup = true }.buttonStyle(.plain).font(.caption2.weight(.semibold)).foregroundStyle(Water.accent)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
                .padding(.bottom, 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            RailRow(icon: "person.text.rectangle", title: "My details",
                    detail: s.saveFailed ? "Not saved" : s.detailsInUse ? (s.profile.items.isEmpty ? "None saved" : "In use") : "Locked",
                    detailIcon: s.saveFailed ? "exclamationmark.triangle.fill" : s.detailsInUse ? "lock.open.fill" : "lock.fill",
                    tint: s.saveFailed ? .orange : s.detailsInUse ? .green : .secondary) { s.showPresets = true }
                .help(s.detailsInUse ? "Your details are being matched. Click to view or change them (Touch ID)."
                                     : "Locked: nothing is matched against your details. Click to unlock with Touch ID.")
            RailRow(icon: "cpu", title: "Processing",
                    detail: s.model == .ready ? "On-device" : (s.model == .loading ? "Loading" : "No model"), detailIcon: showPipeline ? "chevron.down" : "chevron.up",
                    tint: s.model == .missing ? .orange : .secondary) { withAnimation(.spring(duration: 0.3)) { showPipeline.toggle() } }
            RailRow(icon: "gearshape", title: "Settings", detail: "\(s.level.title) level", detailIcon: nil, tint: .secondary) { s.showSetup = true }
                .help("Level, models and your details (⌘,)")
        }.padding(8)
    }
}

struct Stage: View {
    let number: Int, title: String, detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)").font(.caption2.weight(.bold)).frame(width: 16, height: 16).background(Circle().fill(.white.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.weight(.semibold))
                Text(detail).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct Finder: View {
    let on: Bool, text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.caption2).foregroundStyle(on ? .green : .secondary)
            Text(text).font(.caption2).foregroundStyle(on ? .primary : .secondary)
        }.padding(.leading, 24)
    }
}

struct RailRow: View {
    let icon: String, title: String, detail: String, detailIcon: String?
    let tint: Color
    let action: (() -> Void)?
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
            Text(title).font(.callout)
            Spacer(minLength: 4)
            if let detailIcon { Image(systemName: detailIcon).font(.caption2).foregroundStyle(tint) }
            Text(detail).font(.caption).foregroundStyle(tint)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(hover && action != nil ? 0.08 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { action?() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action?() }
    }
}

struct DocRow: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var doc: Doc
    var selected: Bool
    @State private var hover = false
    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                // a stack of sheets behind the first page says "more than one page" before you read the count
                if doc.pageCount > 1 {
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.35)).frame(width: 34, height: 44).offset(x: 6, y: 6)
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.6)).frame(width: 34, height: 44).offset(x: 3, y: 3)
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.9))
                    if let img = doc.thumb { Image(decorative: img, scale: 1).resizable().scaledToFill() }
                }
                .frame(width: 34, height: 44).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(width: 40, height: 50, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 3) {
                Text(doc.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                statusLine.font(.caption)
            }
            Spacer(minLength: 0)
            if hover {
                Button { s.remove(doc) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Close").accessibilityLabel("Close \(doc.name)")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(selected ? 0.16 : (hover ? 0.07 : 0))))
        .contentShape(Rectangle())
        .onTapGesture { s.selectedID = doc.id }
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Document \(doc.name), \(doc.pageCount) \(doc.pageCount == 1 ? "page" : "pages"), \(doc.hiddenCount) hidden")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { s.selectedID = doc.id }
        .contextMenu {
            Button("Export…") { s.export(doc) }.disabled(!doc.canExport)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([doc.url]) }
            Button("Close") { s.remove(doc) }
        }
    }

    @ViewBuilder var statusLine: some View {
        switch doc.status {
        case .reading(let f):
            VStack(alignment: .leading, spacing: 3) {
                Text("Rinsing page \(min(doc.pagesDone + 1, doc.pageCount)) of \(doc.pageCount)").foregroundStyle(.secondary).monospacedDigit()
                WaterBar(value: f)
            }
        case .ready: Text("\(doc.pageCount) \(doc.pageCount == 1 ? "page" : "pages") · \(doc.hiddenCount) hidden").foregroundStyle(.secondary).monospacedDigit()
        case .exporting: Text("Exporting…").foregroundStyle(.secondary)
        case .exported(_, let left, let checked):
            if !checked { Label("Exported, not checked", systemImage: "questionmark.circle.fill").foregroundStyle(.orange) }
            else if left == 0 { Label("Exported, checked", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
            else { Label("\(left) still visible", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        case .failed: Text("Couldn't read").foregroundStyle(.orange)
        }
    }
}
