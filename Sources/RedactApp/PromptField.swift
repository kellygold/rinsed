import SwiftUI
import AppKit

/// The prompt bar's text field, as a plain AppKit field rather than SwiftUI's `TextField`.
/// SwiftUI's field showed a brief box the first time it took focus. This one draws nothing but its text: no bezel,
/// no background, no focus ring, and none of the system's typing helpers (completion, correction, prediction).
struct PromptField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var placeholder: String
    var enabled: Bool
    var submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: text)
        f.delegate = context.coordinator
        f.isBordered = false; f.isBezeled = false; f.drawsBackground = false
        f.focusRingType = .none
        f.font = .preferredFont(forTextStyle: .body)
        f.textColor = .white
        f.lineBreakMode = .byTruncatingTail
        f.cell?.usesSingleLineMode = true; f.cell?.wraps = false; f.cell?.isScrollable = true
        f.isAutomaticTextCompletionEnabled = false
        f.contentType = nil
        f.setAccessibilityLabel("What should change?")
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        f.isEnabled = enabled
        f.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.55), .font: NSFont.preferredFont(forTextStyle: .body)])
        // the bar asked for focus to be dropped (the conversation was folded away)
        if !focused, let w = f.window, w.firstResponder === f.currentEditor() { w.makeFirstResponder(nil) }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PromptField
        init(_ p: PromptField) { parent = p }

        func controlTextDidBeginEditing(_ n: Notification) { quiet(n); if !parent.focused { parent.focused = true } }
        func controlTextDidEndEditing(_ n: Notification) { if parent.focused { parent.focused = false } }
        func controlTextDidChange(_ n: Notification) {
            quiet(n)
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
            if !parent.focused { parent.focused = true }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.text = control.stringValue
            parent.submit()
            return true
        }
        /// The shared editor that does the typing: switch off everything that can pop up beside the text.
        private func quiet(_ n: Notification) {
            guard let editor = (n.userInfo?["NSFieldEditor"] as? NSTextView) ?? ((n.object as? NSTextField)?.currentEditor() as? NSTextView) else { return }
            editor.isAutomaticTextCompletionEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.inlinePredictionType = .no
            editor.insertionPointColor = .white
        }
    }
}
