// A dropdown in the app's glass style.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Reusable dropdown

struct GlassMenuItem: Identifiable {
    let id = UUID()
    var title: String
    var icon: String? = nil
    var dot: Color? = nil
    var isOn: Binding<Bool>? = nil      // a switch row
    var action: (() -> Void)? = nil     // a command row; closes the menu
}

struct GlassMenuSection: Identifiable {
    let id = UUID()
    var title: String? = nil
    var items: [GlassMenuItem]
}

/// The app's one dropdown: a glass panel of rows that match the rest of the interface. Used for Export, the
/// hide filter, and anything added later, so every menu looks and behaves the same.
struct GlassMenu<Label: View>: View {
    var sections: [GlassMenuSection]
    var width: CGFloat = 280
    var edge: Edge = .bottom
    @ViewBuilder var label: () -> Label
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: edge) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        if let t = section.title {
                            Text(t.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(0.6).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
                        }
                        ForEach(section.items) { item in GlassMenuRow(item: item) { open = false } }
                    }
                }
                .padding(8).frame(width: width)
                .preferredColorScheme(.dark)
            }
    }
}

struct GlassMenuRow: View {
    let item: GlassMenuItem
    let close: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 9) {
            if let dot = item.dot { Circle().fill(dot).frame(width: 8, height: 8) }
            if let icon = item.icon { Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary) }
            Text(item.title).font(.callout)
            Spacer(minLength: 8)
            if let isOn = item.isOn {
                Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(item.dot ?? Water.accent)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(hover ? 0.10 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            if let isOn = item.isOn { isOn.wrappedValue.toggle() } else { close(); item.action?() }
        }
    }
}
