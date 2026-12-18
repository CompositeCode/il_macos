import AppKit
import ILDocModel

/// Find and Replace across the main editor **and the table cells** (⌘F). Each cell is its own
/// text view, so `NSTextView`'s own find bar would only search the main buffer, where a table is
/// one U+FFFC. This `NSTextFinderClient` presents one virtual string: the main buffer with each
/// table's character replaced by its cells' text in reading order, each piece ending in a search
/// boundary. A match in a cell makes that cell's editor (if it was drawn as static text) and
/// selects in it; Replace goes through the normal edit path of whichever view holds the match.
@MainActor
final class DocumentFindClient: NSObject, @preconcurrency NSTextFinderClient {
    /// One piece of the virtual string.
    struct Segment {
        var range: NSRange
        /// Main-buffer start (main pieces).
        var mainStart: Int?
        weak var table: TableAttachment?
        var cell: (row: Int, column: Int)?
    }

    unowned let bridge: DocumentModelBridge
    let finder = NSTextFinder()
    private var cached: (segments: [Segment], string: String)?

    init(bridge: DocumentModelBridge) {
        self.bridge = bridge
        super.init()
        finder.client = self
        finder.isIncrementalSearchingEnabled = true
        finder.incrementalSearchingShouldDimContentView = false
    }

    /// The document changed: the virtual string is rebuilt on the next request.
    func invalidate() {
        guard cached != nil else { return }
        cached = nil
        finder.noteClientStringWillChange()
    }

    func perform(_ action: NSTextFinder.Action) {
        if finder.findBarContainer == nil { finder.findBarContainer = bridge.textView.enclosingScrollView }
        finder.performAction(action)
    }

    func validate(_ action: NSTextFinder.Action) -> Bool {
        if finder.findBarContainer == nil { finder.findBarContainer = bridge.textView.enclosingScrollView }
        return finder.validateAction(action)
    }

    // MARK: The virtual string

    var segments: [Segment] { build().segments }

    private func build() -> (segments: [Segment], string: String) {
        if let cached { return cached }
        var segments: [Segment] = []
        var out = ""
        var length = 0
        let main = bridge.storage.string as NSString
        var cursor = 0
        func addMain(upTo end: Int) {
            guard end > cursor else { return }
            let piece = main.substring(with: NSRange(location: cursor, length: end - cursor))
            segments.append(Segment(range: NSRange(location: length, length: piece.utf16.count), mainStart: cursor))
            out += piece
            length += piece.utf16.count
        }
        for table in bridge.attachments.allTables where table.path.count == 1 {
            guard let start = bridge.offset(forTopBlock: table.path[0]) else { continue }
            addMain(upTo: start)
            cursor = start + 1 // skip the table's U+FFFC; its "\n" goes with the next piece
            for cell in table.map.rects.keys.sorted(by: { ($0.row, $0.index) < ($1.row, $1.index) }) {
                let text = table.cellText(row: cell.row, column: cell.index)
                segments.append(Segment(range: NSRange(location: length, length: text.utf16.count), table: table, cell: (cell.row, cell.index)))
                out += text
                length += text.utf16.count
            }
        }
        addMain(upTo: main.length)
        cached = (segments, out)
        return (segments, out)
    }

    var string: String { build().string }

    func stringLength() -> Int { (string as NSString).length }

    func string(at characterIndex: Int, effectiveRange outRange: NSRangePointer, endsWithSearchBoundary outFlag: UnsafeMutablePointer<ObjCBool>) -> String {
        let (segments, string) = build()
        guard let segment = segments.first(where: { NSLocationInRange(characterIndex, $0.range) }) ?? segments.last else {
            outRange.pointee = NSRange(location: 0, length: 0)
            outFlag.pointee = true
            return ""
        }
        outRange.pointee = segment.range
        outFlag.pointee = true
        return (string as NSString).substring(with: segment.range)
    }

    /// The segment holding a virtual range, the view showing it, and the range in that view.
    func locate(_ range: NSRange, makeEditor: Bool = true) -> (segment: Segment, bridge: DocumentModelBridge, local: NSRange)? {
        let all = segments
        guard let segment = all.first(where: { NSLocationInRange(range.location, $0.range) })
                ?? all.last(where: { range.length == 0 && range.location == NSMaxRange($0.range) }) else { return nil }
        let offset = range.location - segment.range.location
        let length = min(range.length, segment.range.length - offset)
        if let start = segment.mainStart {
            return (segment, bridge, NSRange(location: start + offset, length: length))
        }
        guard let table = segment.table, let cell = segment.cell else { return nil }
        let editor = makeEditor ? table.editor(row: cell.row, column: cell.column) : table.existingEditor(row: cell.row, column: cell.column)
        guard let editor else { return nil }
        return (segment, editor, NSRange(location: offset, length: length))
    }

    /// A view's selection as a virtual range.
    func virtualRange(of view: DocumentModelBridge) -> NSRange? {
        let local = view.selectedRange
        for segment in segments {
            if let start = segment.mainStart, view === bridge, local.location >= start, local.location <= start + segment.range.length {
                return NSRange(location: segment.range.location + local.location - start, length: local.length)
            }
            if let table = segment.table, let cell = segment.cell, view.cell?.attachment === table,
               view.cell?.row == cell.row, view.cell?.column == cell.column {
                return NSRange(location: segment.range.location + local.location, length: local.length)
            }
        }
        return nil
    }

    // MARK: Selection

    var isSelectable: Bool { true }
    var isEditable: Bool { !bridge.document.isReadOnly }
    var allowsMultipleSelection: Bool { false }

    /// The focused view: the main editor or the cell editor with the keyboard.
    private var focused: DocumentModelBridge {
        if let responder = bridge.textView.window?.firstResponder as? DocTextView, let owner = responder.bridge,
           owner === bridge || owner.cell?.attachment?.host === bridge { return owner }
        return bridge.attachments.allTables.compactMap(\.lastFocused).first { $0.textView.window?.firstResponder === $0.textView } ?? bridge
    }

    var firstSelectedRange: NSRange { virtualRange(of: focused) ?? NSRange(location: 0, length: 0) }

    var selectedRanges: [NSValue] {
        get { [NSValue(range: firstSelectedRange)] }
        set {
            guard let range = newValue.first?.rangeValue, let (_, view, local) = locate(range) else { return }
            if view !== bridge { view.cell?.attachment?.gridView?.layoutSubtreeIfNeeded() }
            view.textView.window?.makeFirstResponder(view.textView)
            view.select(local)
            if let table = view.cell?.attachment { table.lastFocused = view }
        }
    }

    func scrollRangeToVisible(_ range: NSRange) {
        guard let (_, view, local) = locate(range) else { return }
        if view === bridge {
            view.textView.scrollRangeToVisible(local)
        } else if let rect = rects(for: local, in: view).first {
            view.textView.scrollToVisible(rect)
        }
    }

    var visibleCharacterRanges: [NSValue] {
        // The whole virtual string: incremental highlighting then covers cells too. Cheap for
        // typical documents; the find bar computes matches lazily.
        [NSValue(range: NSRange(location: 0, length: stringLength()))]
    }

    // MARK: Views and geometry

    func contentView(at index: Int, effectiveCharacterRange outRange: NSRangePointer) -> NSView {
        guard let (segment, view, _) = locate(NSRange(location: index, length: 0)) else {
            outRange.pointee = NSRange(location: 0, length: stringLength())
            return bridge.textView
        }
        outRange.pointee = segment.range
        return view.textView
    }

    func rects(forCharacterRange range: NSRange) -> [NSValue]? {
        guard let (_, view, local) = locate(range) else { return nil }
        if view !== bridge { view.cell?.attachment?.gridView?.layoutSubtreeIfNeeded() }
        return rects(for: local, in: view).map { NSValue(rect: $0) }
    }

    private func rects(for range: NSRange, in view: DocumentModelBridge) -> [NSRect] {
        guard let layout = view.textView.textLayoutManager, let textRange = view.textRange(range) else { return [] }
        var out: [NSRect] = []
        let origin = view.textView.textContainerOrigin
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            out.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return out
    }

    // MARK: Replace

    func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool { isEditable }

    func replaceCharacters(in range: NSRange, with string: String) {
        guard let (_, view, local) = locate(range) else { return }
        view.textView.insertText(string, replacementRange: local)
    }

    func didReplaceCharacters() { invalidate() }
}

extension DocumentModelBridge {
    /// Find across the document and its table cells (main editor only).
    var findClient: DocumentFindClient? {
        if isCellEditor { return cell?.attachment?.host?.findClient }
        if let existing = objc_getAssociatedObject(self, &DocumentFindClient.key) as? DocumentFindClient { return existing }
        let client = DocumentFindClient(bridge: self)
        objc_setAssociatedObject(self, &DocumentFindClient.key, client, .OBJC_ASSOCIATION_RETAIN)
        return client
    }

    /// The find client if one was made (changes invalidate it).
    var existingFindClient: DocumentFindClient? { objc_getAssociatedObject(self, &DocumentFindClient.key) as? DocumentFindClient }
}

extension DocumentFindClient {
    nonisolated(unsafe) static var key = 0
}
