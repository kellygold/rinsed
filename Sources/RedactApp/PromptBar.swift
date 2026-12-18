// The prompt bar and the conversation above it.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Prompt bar

/// A capsule at the bottom of the page that opens upward into a small chat: your requests, what each one did, and an
/// Undo beside every answer. Each document keeps its own conversation. It folds back into the capsule when you click
/// anywhere else, press Escape, or switch document. The model behind it is local and can only switch found items on or off.
struct PromptBar: View {
    @EnvironmentObject var s: AppState
    @State private var text = ""
    @State private var frame = CGRect.zero
    @State private var monitor: Any?
    @State private var focused = false
    private var open: Bool { s.chatOpen && !s.chat.isEmpty }
    var body: some View {
        VStack(spacing: 0) {
            if open {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(s.chat) { turn in ChatExchange(turn: turn).id(turn.id) }
                        }
                        .padding(14)
                    }
                    .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
                    .onChange(of: s.chat.count) { if let last = s.chat.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
                    .onChange(of: s.chat.last?.reply) { if let last = s.chat.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
                    .onAppear { if let last = s.chat.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                Rectangle().fill(.white.opacity(0.14)).frame(height: 1)
            }
            HStack(spacing: 10) {
                if s.promptBusy { RinseDrops(size: 16) } else { Image(systemName: "sparkles").foregroundStyle(Water.accent) }
                if let doc = s.selected, doc.pageCount > 1 { ScopeChip(doc: doc) }
                PromptField(text: $text, focused: $focused,
                            placeholder: (s.selected?.pageCount ?? 1) > 1 ? "What should change?" : "Tell it what to change, e.g. “don't redact the transactions”",
                            enabled: !s.promptBusy) { s.ask(text); text = "" }
                    .frame(height: 20)
                if !text.isEmpty {
                    Button { s.ask(text); text = "" } label: { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                        .buttonStyle(.plain).foregroundStyle(Water.accent).accessibilityLabel("Send")
                } else if !s.chat.isEmpty {
                    Button { withAnimation(.spring(duration: 0.3)) { s.chatOpen.toggle() } } label: {
                        Image(systemName: open ? "chevron.down" : "bubble.left.and.text.bubble.right").font(.callout)
                    }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7)).accessibilityLabel(open ? "Hide conversation" : "Show conversation")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 480)
        // Solid and dark on purpose: this floats over a white page, where a see-through panel turns grey and unreadable.
        .background(Color(red: 0.09, green: 0.10, blue: 0.13), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(focused ? Water.accent.opacity(0.9) : .white.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 24, y: 10)
        .environment(\.colorScheme, .dark)
        .background(GeometryReader { g in Color.clear.onAppear { frame = g.frame(in: .global) }.onChange(of: g.frame(in: .global)) { frame = g.frame(in: .global) } })
        .animation(.spring(duration: 0.32), value: open)
        .animation(.spring(duration: 0.32), value: s.chat.count)
        .onChange(of: focused) { if focused, !s.chat.isEmpty { s.chatOpen = true } }
        .onChange(of: s.chatOpen) { if !s.chatOpen { focused = false } }
        .onExitCommand { s.chatOpen = false }
        .onAppear {
            // a click anywhere outside the panel folds it away (and still does whatever the click was for)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                if s.chatOpen, let view = event.window?.contentView {
                    let p = CGPoint(x: event.locationInWindow.x, y: view.bounds.height - event.locationInWindow.y)
                    if !frame.insetBy(dx: -6, dy: -6).contains(p) { s.chatOpen = false }
                }
                return event
            }
        }
        .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }
}

/// Says, and switches, what a request applies to: the page in view or the whole document.
/// Quiet on purpose: plain text that reads as part of the sentence ("Page 3 | what should change?"), not another button.
struct ScopeChip: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var doc: Doc
    @State private var hover = false
    var body: some View {
        HStack(spacing: 10) {
            Button { s.chatWholeDocument.toggle() } label: {
                HStack(spacing: 5) {
                    Text(s.chatWholeDocument ? "All \(doc.pageCount) pages" : "Page \(doc.page + 1)").monospacedDigit()
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 9, weight: .semibold)).opacity(0.6)   // a swap, not a menu: one click flips it
                }
                .font(.callout.weight(.medium)).foregroundStyle(.white.opacity(hover ? 1 : 0.8))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.white.opacity(hover ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(s.chatWholeDocument ? "Requests apply to every page. Slower on long documents. Click for this page only." : "Requests apply to the page in view. Click to apply them to the whole document.")
            .accessibilityLabel(s.chatWholeDocument ? "Applies to all pages" : "Applies to this page")
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 16)
        }
        .padding(.leading, -4)
    }
}

struct ChatExchange: View {
    @EnvironmentObject var s: AppState
    let turn: AppState.ChatTurn
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 60)
                Text(turn.request).font(.callout)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(Water.accent, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(.white)
            }
            if let reply = turn.reply {
                HStack {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(reply).font(.callout).foregroundStyle(.white.opacity(turn.undone ? 0.5 : 0.95)).strikethrough(turn.undone, color: .white.opacity(0.5))
                            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        if turn.undone {
                            Label("Undone", systemImage: "checkmark").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.6))
                        } else if !turn.previous.isEmpty {
                            Button { s.undo(turn) } label: {
                                Label("Undo", systemImage: "arrow.uturn.backward").font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(.white.opacity(0.14), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
                                    .foregroundStyle(.white)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.12)))
                    Spacer(minLength: 44)
                }
            } else {
                HStack(spacing: 8) { Text(s.chatProgress ?? "Rinsing…").font(.callout).foregroundStyle(.white.opacity(0.7)) }
            }
        }
    }
}
