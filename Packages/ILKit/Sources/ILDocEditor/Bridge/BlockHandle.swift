import AppKit
import ILDocModel

/// The grip shown in the left margin beside the top-level block under the pointer. Dragging it
/// moves the block (drop it between two others); it's also how embed cards and rules move.
@MainActor
final class BlockHandleView: NSView {
    weak var textView: DocTextView?
    var topIndex = 0
    private var downEvent: NSEvent?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag to move this block"
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        let tinted = image?.withSymbolConfiguration(.init(paletteColors: [.tertiaryLabelColor]))
        (tinted ?? image)?.draw(in: bounds.insetBy(dx: 2, dy: 3))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) { downEvent = event }

    override func mouseDragged(with event: NSEvent) {
        guard downEvent != nil, let textView else { return }
        downEvent = nil
        textView.beginBlockDrag(topIndex: topIndex, event: event, image: textView.snapshotOfTopBlock(topIndex))
    }
}

extension DocTextView {
    static let blockDragType = NSPasteboard.PasteboardType("com.interlinedlist.doc-block")

    /// Starts dragging the top-level block `topIndex` (from the grip or an embed card).
    func beginBlockDrag(topIndex: Int, event: NSEvent, image: NSImage?) {
        guard let bridge, !bridge.document.isReadOnly else { return }
        let item = NSPasteboardItem()
        item.setString("\(topIndex)", forType: Self.blockDragType)
        if bridge.tree.children.indices.contains(topIndex) {
            item.setString(MarkdownSerializer.markdown(PMNode(type: "doc", content: [bridge.tree.children[topIndex]])), forType: .string)
        }
        let point = convert(event.locationInWindow, from: nil)
        let size = image?.size ?? NSSize(width: 200, height: 22)
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        dragItem.setDraggingFrame(NSRect(x: point.x - 12, y: point.y - size.height / 2, width: size.width, height: size.height), contents: image)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    /// Where a dragged block lands for a drop at `characterIndex`: before the block there, or
    /// after it when the drop is in its second half.
    func blockDropTarget(characterIndex: Int) -> Int? {
        guard let bridge, let ref = bridge.lineRef(at: characterIndex),
              let start = bridge.offset(forTopBlock: ref.block) else { return nil }
        let length = bridge.topBlockLength(ref.block)
        return characterIndex - start <= max(length - 1, 0) / 2 ? ref.block : ref.block + 1
    }

    func handleBlockDrop(from: Int, characterIndex: Int) -> Bool {
        guard let bridge, let target = blockDropTarget(characterIndex: characterIndex) else { return false }
        return bridge.moveTopBlock(from: from, to: target)
    }

    // MARK: The grip

    var blockHandle: BlockHandleView {
        if let existing = subviews.compactMap({ $0 as? BlockHandleView }).first { return existing }
        let handle = BlockHandleView(frame: NSRect(x: 2, y: 0, width: 18, height: 20))
        handle.textView = self
        handle.isHidden = true
        addSubview(handle)
        return handle
    }

    /// Shows the grip beside the top-level block under `point` (view coordinates).
    func updateBlockHandle(at point: NSPoint) {
        guard let bridge, !bridge.document.isReadOnly, !bridge.isCellEditor, let frame = topBlockFrame(at: point) else {
            if let handle = subviews.compactMap({ $0 as? BlockHandleView }).first { handle.isHidden = true }
            return
        }
        let handle = blockHandle
        handle.topIndex = frame.index
        handle.frame = NSRect(x: max(textContainerOrigin.x - 22, 1), y: frame.rect.minY + 1, width: 18, height: 20)
        handle.isHidden = false
    }

    /// The top-level block under `point` and the frame of its first line (view coordinates).
    func topBlockFrame(at point: NSPoint) -> (index: Int, rect: NSRect)? {
        guard let layout = textLayoutManager, let content = textContentStorage, let bridge else { return nil }
        let inContainer = NSPoint(x: max(point.x - textContainerOrigin.x, 30), y: point.y - textContainerOrigin.y)
        guard let fragment = layout.textLayoutFragment(for: inContainer) else { return nil }
        let index = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard let ref = bridge.lineRef(at: index), let start = bridge.offset(forTopBlock: ref.block),
              let location = content.location(content.documentRange.location, offsetBy: start),
              let first = layout.textLayoutFragment(for: location) else { return nil }
        let frame = first.layoutFragmentFrame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        return (ref.block, frame)
    }

    func snapshotOfTopBlock(_ index: Int) -> NSImage? {
        guard let bridge, let start = bridge.offset(forTopBlock: index) else { return nil }
        let range = NSRange(location: start, length: max(bridge.topBlockLength(index) - 1, 1))
        let text = (textStorage?.attributedSubstring(from: range).string ?? "").prefix(60)
        let label = NSAttributedString(string: String(text), attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        let size = NSSize(width: min(label.size().width + 16, 360), height: 24)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.controlBackgroundColor.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 5, yRadius: 5).fill()
        label.draw(at: NSPoint(x: 8, y: 4))
        image.unlockFocus()
        return image
    }
}

extension DocumentModelBridge {
    func topBlockLength(_ index: Int) -> Int { blocks.indices.contains(index) ? blocks[index].length : 0 }
}
