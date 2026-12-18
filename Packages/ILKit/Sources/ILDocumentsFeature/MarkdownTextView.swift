import AppKit
import ILCore
import SwiftUI

/// Talks to the editor's `NSTextView`: toolbar transforms (with undo), the selection for comments,
/// and undo/redo. The text view stays the single owner of the buffer while editing.
@MainActor
@Observable
final class EditorTextController {
    @ObservationIgnored weak var textView: NSTextView?
    private(set) var selectedText = ""

    func apply(_ action: MarkdownAction) {
        guard let textView else { return }
        let result = MarkdownFormatting.apply(action, to: textView.string, selection: textView.selectedRange())
        replaceAll(with: result)
    }

    func insertImage(alt: String, url: String) {
        guard let textView else { return }
        replaceAll(with: MarkdownFormatting.image(alt: alt, url: url, in: textView.string, selection: textView.selectedRange()))
    }

    func undo() { textView?.undoManager?.undo() }
    func redo() { textView?.undoManager?.redo() }
    var canUndo: Bool { textView?.undoManager?.canUndo ?? false }

    func selectionChanged() {
        guard let textView else { selectedText = ""; return }
        selectedText = (textView.string as NSString).substring(with: textView.selectedRange())
    }

    /// Replaces the whole buffer as one undoable change and selects the result's selection.
    private func replaceAll(with result: MarkdownFormatting.Result) {
        guard let textView else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        guard textView.shouldChangeText(in: full, replacementString: result.text) else { return }
        textView.textStorage?.replaceCharacters(in: full, with: result.text)
        textView.didChangeText()
        textView.setSelectedRange(result.selection)
        textView.window?.makeFirstResponder(textView)
        selectionChanged()
    }
}

/// The Markdown editing surface: a plain-text `NSTextView` with the standard macOS text services
/// (spelling, Writing Tools, dictation, Find & Replace). The live preview renders beside it.
struct MarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let controller: EditorTextController

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize + 1, weight: .regular)
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.string = text
        textView.isEditable = isEditable
        textView.setAccessibilityIdentifier("doc-editor")
        textView.setAccessibilityLabel("Document text")
        controller.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        controller.textView = textView
        textView.isEditable = isEditable
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextView
        init(_ parent: MarkdownTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string { parent.text = textView.string }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            parent.controller.selectionChanged()
        }
    }
}
