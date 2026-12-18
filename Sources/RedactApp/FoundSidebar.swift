// The Found list on the right: groups, rows and their switches.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Findings

struct Sidebar: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var doc: Doc
    @AppStorage("foundGrouping") private var byPage = false
    @State private var collapsed: Set<String> = []

    private struct Group: Identifiable { let id: String; let title: String; let color: Color; let items: [Finding] }

    private var groups: [Group] {
        if byPage {
            return Dictionary(grouping: doc.findings, by: \.page).sorted { $0.key < $1.key }.map { page, items in
                Group(id: "page-\(page)", title: "Page \(page + 1)", color: .white.opacity(0.55),
                      items: items.sorted { ($0.rect.maxY, -$0.rect.minX) > ($1.rect.maxY, -$1.rect.minX) })   // top to bottom
            }
        }
        let byKind = Dictionary(grouping: doc.findings, by: \.kind)
        let kinds = KindStyle.order.filter { byKind[$0] != nil } + Set(byKind.keys).subtracting(KindStyle.order).sorted()
        return kinds.map { Group(id: "kind-\($0)", title: KindStyle.of($0).title, color: KindStyle.of($0).color, items: byKind[$0] ?? []) }
    }

    var body: some View {
        let groups = groups
        let allCollapsed = !groups.isEmpty && groups.allSatisfy { collapsed.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Found").font(.system(size: 20, weight: .semibold, design: .rounded))
                Text("\(doc.findings.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                GlassMenu(sections: [GlassMenuSection(title: "Hide by default, in every document",
                    items: KindStyle.order.filter { $0 != "manual" && $0 != "custom" }.map { kind in
                        GlassMenuItem(title: KindStyle.of(kind).title, dot: KindStyle.of(kind).color,
                                      isOn: Binding(get: { !s.profile.visibleKinds.contains(kind) }, set: { s.setHidesByDefault(kind, $0) }))
                    })], width: 310) {
                    Image(systemName: "slider.horizontal.3").padding(6)
                }
                .help("What to hide by default")
            }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            HStack(spacing: 8) {
                Picker("Group by", selection: $byPage) {
                    Text("By type").tag(false)
                    Text("By page").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 150)
                Spacer()
                Button(allCollapsed ? "Expand all" : "Collapse all") {
                    withAnimation(.easeInOut(duration: 0.18)) { collapsed = allCollapsed ? [] : Set(groups.map(\.id)) }
                }
                .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(.secondary).disabled(groups.isEmpty)
            }.padding(.horizontal, 16).padding(.bottom, 10)
            Divider().opacity(0.4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if groups.isEmpty, doc.status == .ready {
                        Text("Nothing found. Add your details, or drag on the page to draw a box.").foregroundStyle(.secondary).padding(.top, 8)
                    }
                    ForEach(groups) { g in
                        let open = !collapsed.contains(g.id)
                        Section {
                            if open {
                                ForEach(g.items) { f in
                                    FindingRow(f: f, color: KindStyle.of(f.kind).color,
                                               toggle: { doc.page = f.page; doc.toggle(f.id) },
                                               goTo: { doc.page = f.page },
                                               never: f.detector == "manual" || !s.detailsInUse ? nil : { s.neverRedact(f) },
                                               remove: f.detector == "manual" ? { doc.remove(f.id) } : nil, showKind: byPage)
                                }
                            }
                        } header: {
                            GroupHeader(title: g.title, color: g.color, count: g.items.count, hidden: g.items.lazy.filter { $0.enabled && (byPage || $0.kinds.count == 1) }.count, open: open,
                                        flip: { withAnimation(.easeInOut(duration: 0.18)) { if open { collapsed.insert(g.id) } else { collapsed.remove(g.id) } } },
                                        // Showing a type shows only the items that are nothing else: one that two finders
                                        // called a phone and an account is not uncovered by "show phone numbers".
                                        set: { on in doc.set(g.items.filter { on || byPage || $0.kinds.count == 1 }.map(\.id), enabled: on) })
                        }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 12)
                .id(byPage)   // rebuild the rows when the grouping changes, so each row's right-hand label switches with it
            }
            Divider().opacity(0.4)
            Label("Processed on this Mac. Nothing leaves it.", systemImage: "lock.fill")
                .font(.caption).foregroundStyle(.secondary).padding(14)
        }
        .glass(26)
    }
}

/// A section heading in the Found list: click the name to fold or unfold it, use the switch to hide or show all of it.
struct GroupHeader: View {
    let title: String
    let color: Color
    let count: Int
    let hidden: Int
    let open: Bool
    let flip: () -> Void
    let set: (Bool) -> Void
    var body: some View {
        HStack(spacing: 8) {
            Button(action: flip) {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                    Circle().fill(color).frame(width: 8, height: 8)
                    // the title keeps to one line and gives way first; the count always sits at the right, beside the switch
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 6)
                    // folded, the count has to carry what the rows would have shown
                    Text(open ? "\(count)" : "\(hidden) of \(count) hidden").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(count) items, \(open ? "expanded" : "collapsed")")
            Toggle("", isOn: Binding(get: { hidden > 0 }, set: set)).toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(color)
                .help(hidden > 0 ? "Show all of these" : "Hide all of these")
                .accessibilityLabel("Hide everything under \(title)")
        }
        .padding(.horizontal, 4).padding(.top, 14).padding(.bottom, 4)
    }
}

struct FindingRow: View {
    let f: Finding
    let color: Color
    let toggle: () -> Void
    let goTo: () -> Void
    let never: (() -> Void)?
    var remove: (() -> Void)? = nil
    /// Under a page heading the page number is noise; the kind of item is what tells rows apart.
    var showKind = false
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: f.enabled ? "eye.slash.fill" : "eye").font(.caption).foregroundStyle(f.enabled ? color : .secondary).frame(width: 16)
            Text(masked(f.text)).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle).foregroundStyle(f.enabled ? .primary : .secondary)
            Spacer()
            if f.detector.hasPrefix("gliner") { Image(systemName: "sparkles").font(.caption2).foregroundStyle(.tertiary).help("Found by the on-device model") }
            if lines > 1 { Text("\(lines) lines").font(.caption2).foregroundStyle(.tertiary).lineLimit(1).fixedSize() }
            Text(showKind ? kindTitle : "page \(f.page + 1)").font(.caption2).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
        }
        .help(lines > 1 ? "\(kindTitle), over \(lines) lines. One switch for all of it; drag over the page to hide just a part." : kindTitle)
        .padding(.vertical, 5).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(hover ? 0.10 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kindTitle), \(masked(f.text)), page \(f.page + 1), \(f.enabled ? "hidden" : "visible")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, toggle)
        .contextMenu {
            Button("Go to page \(f.page + 1)", action: goTo)
            if let remove { Button("Remove this mark", action: remove) }
            if let never { Button("Never hide “\(masked(f.text))” again", action: never) }
        }
    }

    /// How many lines of the page the item is on.
    var lines: Int { f.lines.count }

    /// What it is. Two names when finders took the same spot for two things ("Phone / Account number").
    var kindTitle: String {
        ([f.kind] + f.kinds.subtracting([f.kind]).sorted()).map { KindStyle.of($0).title }.joined(separator: " / ")
    }

    /// The list itself should not show the secret in full.
    func masked(_ t: String) -> String {
        // Counted in letters and digits, so "48-21" is masked like "4821": the first character of a short value,
        // one at each end of a medium one, two at each end of a long one.
        let n = t.filter { $0.isLetter || $0.isNumber }.count
        let (lead, tail) = n <= 4 ? (1, 0) : n <= 6 ? (1, 1) : (2, 2)
        var i = 0, out = ""
        for ch in t {
            guard ch.isLetter || ch.isNumber else { out.append(ch == " " ? " " : "•"); continue }
            out.append(i < lead || i >= n - tail ? ch : "•"); i += 1
        }
        guard out.count > 16 else { return out }
        return String(out.prefix(7)) + "…" + String(out.suffix(7))
    }
}
