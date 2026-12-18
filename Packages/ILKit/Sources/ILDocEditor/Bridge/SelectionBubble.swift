import AppKit

/// The **Send to…** bubble over a text selection (spec 7.3, 12): a small button just above the
/// selection's first line. The host opens Send to… with the selection as the source.
@MainActor
final class SelectionBubbleButton: NSButton {
    weak var bridge: DocumentModelBridge?

    static func make(for bridge: DocumentModelBridge) -> SelectionBubbleButton {
        let button = SelectionBubbleButton(title: "Send to…", target: nil, action: nil)
        button.bridge = bridge
        button.target = button
        button.action = #selector(send)
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel("Send selection to…")
        button.setAccessibilityIdentifier("doc-send-selection-bubble")
        button.sizeToFit()
        button.isHidden = true
        return button
    }

    @objc func send() { bridge?.onSendSelection?() }
}

extension DocumentModelBridge {
    /// Whether the bubble should show: a host that handles it, and a settled, non-empty selection.
    public var wantsSelectionBubble: Bool {
        onSendSelection != nil && selectedRange.length > 0 && !isComposing && !isCellEditor
    }

    var selectionBubble: SelectionBubbleButton {
        if let existing = textView.subviews.compactMap({ $0 as? SelectionBubbleButton }).first { return existing }
        let bubble = SelectionBubbleButton.make(for: self)
        textView.addSubview(bubble)
        return bubble
    }

    func updateSelectionBubble() {
        guard wantsSelectionBubble, textView.window != nil,
              let range = textRange(NSRange(location: selectedRange.location, length: 0)), let layout = textView.textLayoutManager else {
            textView.subviews.compactMap { $0 as? SelectionBubbleButton }.forEach { $0.isHidden = true }
            return
        }
        var caret = CGRect.zero
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in caret = frame; return false }
        let bubble = selectionBubble
        let origin = textView.textContainerOrigin
        let size = bubble.fittingSize
        let x = min(max(caret.minX + origin.x, 4), max(textView.bounds.width - size.width - 4, 4))
        let y = max(caret.minY + origin.y - size.height - 4, 2)
        bubble.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        bubble.isHidden = false
    }
}
