import AppKit
import ILCore
import ILDocModel
import OSLog

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor.Bridge")

/// One top-level block of the scope and its lines in the buffer.
struct RenderedBlock: Equatable {
    var location: Int
    /// Including every line's "\n".
    var length: Int
    var lines: [RenderedLine]
}

/// The two-way binding between a TextKit 2 `NSTextView` and the Yjs tree (spec 7.3 step 2,
/// S-1 section 6), for one scope: the whole document, or one table cell.
///
/// - **Typing inside one textblock** is buffer-first: the edit goes to the `Y.XmlText` at the
///   caret in one transaction and the text view applies it as usual.
/// - **Everything structural** (Return, Backspace at a block start, Tab, multi-block deletes,
///   paste, block types, tasks, tables) is model-first: a pure tree command, written to Yjs as a
///   minimal diff, then only the changed top-level blocks are re-rendered.
/// - **Input methods**: while there is marked text nothing goes to Yjs. When the composition
///   commits, the line is diffed against the model and written as one update. Remote changes wait.
/// - **Remote changes and undo** re-render the changed blocks and restore the selection from Yjs
///   relative positions.
@MainActor
public final class DocumentModelBridge: NSObject, EditorDocumentObserver {
    public let document: EditorDocument
    public let textView: DocTextView
    private let scopeProvider: () -> [Int]?
    /// Main-editor observers refresh before cell editors (cells find their path through it).
    public let isCellEditor: Bool

    private(set) var root: PMNode
    private(set) var blocks: [RenderedBlock] = []
    private var renderer: LineRenderer
    private var applyingDepth = 0
    private var pendingRestyle: (range: NSRange, marks: [PMMark])?
    private var composition: (block: Int, line: Int)?
    private var savedSelection: (anchor: String, head: String, fallback: NSRange)?
    /// The Markdown shortcut just applied (Backspace right after it restores the typed text).
    var lastInputRule: (caret: Int, typed: String, before: TextPosition)?
    var suppressInputRules = false
    /// Marks toggled with no selection (ProseMirror `storedMarks`), used by the next typing.
    public var storedMarks: [PMMark]?
    /// Selection changes as relative positions, for awareness.
    public var onSelectionChange: ((_ anchor: TextPosition?, _ head: TextPosition?) -> Void)?
    /// Loads, searches and opens embeds (live cards, slash commands, paste a link).
    public var embeds: EmbedProvider?
    /// Loads `image` nodes (default: a shared URLSession loader).
    public var imageLoader: DocumentImageLoader?
    /// Pasted or dropped image data (file name, content type): the host asks for alt text,
    /// uploads it with `purpose: "document"` and calls `insertImage`. Nil: images aren't pasted.
    public var onImagePaste: ((Data, String, String) -> Void)?
    /// `/message`, `/list`, `/doc`, `/embed` at the start of a line.
    public lazy var slashMenu = SlashMenu(bridge: self)
    /// Decides what a pasted InterlinedList link becomes (default: a menu at the caret).
    public var linkPasteChooser: ((DocumentModelBridge, String) -> LinkPasteChoice)?
    /// The host's selection hook (toolbar state, comment quotes, Send selection…).
    public var onSelectionChanged: (() -> Void)?
    /// The Send to… bubble over a selection; nil hides it.
    public var onSendSelection: (() -> Void)?
    /// ⌘K or the toolbar's link button: the host asks for a URL and calls `setLink`.
    public var onRequestLink: (() -> Void)?
    /// A click on an ordered list's number: the host asks for a new start and calls the closure
    /// (default: a small popover at the number).
    public var onRequestListStart: ((_ current: Int, _ set: @escaping (Int) -> Void) -> Void)?
    /// Messages, rows or lists dropped on the document (`SendDragItem` JSON), with the heading above
    /// the drop point: the host starts Send to… into this document (spec 7.3, 12).
    public var onSendItemsDropped: ((_ items: [SendDragItem], _ afterHeading: String?) -> Void)?
    /// A click on a highlighted comment quote: the host focuses its thread.
    public var onCommentClicked: ((String) -> Void)?
    /// Comment quotes to highlight (`setCommentQuotes`) and what they resolved to.
    var commentQuotes: [(id: String, quote: String)] = []
    var commentRanges: [(id: String, range: NSRange)] = []
    /// Collaborators' selections (drawn with the comment highlights as rendering attributes).
    var remoteSelections: [(range: NSRange, color: NSColor)] = []
    let attachments: AttachmentStore
    /// Set on cell editors: which table cell this bridge edits.
    var cell: CellContext?

    struct CellContext {
        weak var attachment: TableAttachment?
        var row: Int
        var column: Int
        init(_ attachment: TableAttachment, _ row: Int, _ column: Int) {
            self.attachment = attachment; self.row = row; self.column = column
        }
    }

    var scope: [Int]? { scopeProvider() }
    var theme: EditorTheme { renderer.theme }

    /// Stops following the document (a cell editor whose cell is gone).
    func detach() {
        document.removeObserver(self)
        textView.removeFromSuperview()
    }

    /// Whether a change at `changed` can touch this view's scope (one path is a prefix of the other).
    func overlaps(_ changed: [Int]?) -> Bool {
        guard let changed, let scope else { return true }
        let n = min(changed.count, scope.count)
        return Array(changed.prefix(n)) == Array(scope.prefix(n))
    }

    public convenience init(document: EditorDocument, theme: EditorTheme = EditorTheme()) throws {
        try self.init(document: document, scope: { [] }, isCellEditor: false, theme: theme)
    }

    init(document: EditorDocument, scope: @escaping () -> [Int]?, isCellEditor: Bool, theme: EditorTheme = EditorTheme()) throws {
        self.document = document
        self.scopeProvider = scope
        self.isCellEditor = isCellEditor
        self.textView = DocTextView.make()
        self.attachments = AttachmentStore()
        self.renderer = LineRenderer(theme: theme)
        self.root = PMNode(type: "doc")
        super.init()
        renderer.attachments = attachments
        renderer.tablesAsUnits = !isCellEditor
        attachments.bridge = self
        textView.bridge = self
        textView.delegate = self
        textView.textLayoutManager?.delegate = self
        textView.isEditable = !document.isReadOnly
        try reload()
        document.addObserver(self)
    }

    // MARK: Loading and rendering

    /// Reads the scope from Yjs and renders it from scratch.
    public func reload() throws {
        guard let scope else { return }
        let node = try document.yrs.node(at: scope)
        root = node
        let out = NSMutableAttributedString()
        blocks = []
        for (i, block) in node.children.enumerated() {
            let (text, lines) = renderer.render(block, topIndex: i)
            blocks.append(RenderedBlock(location: out.length, length: text.length, lines: lines))
            out.append(text)
        }
        applying { storage.setAttributedString(out) }
        attachments.reindex(blocks: blocks, root: root)
    }

    var storage: NSTextStorage { textView.textStorage! }

    private func applying(_ body: () -> Void) {
        applyingDepth += 1
        defer { applyingDepth -= 1 }
        if let contentStorage = textView.textContentStorage {
            contentStorage.performEditingTransaction { body() }
        } else {
            body()
        }
    }

    /// Re-renders only what differs between the cached tree and `newRoot`.
    private func apply(_ newRoot: PMNode) {
        let old = root.children, new = newRoot.children
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let oldMid = prefix..<(old.count - suffix), newMid = prefix..<(new.count - suffix)
        root = newRoot
        if oldMid.isEmpty && newMid.isEmpty { return }
        if oldMid.count == newMid.count {
            // Pairwise, back to front so earlier locations stay valid.
            for k in oldMid.reversed() where old[k] != new[k] {
                if old[k].type == "table", new[k].type == "table", !isCellEditor,
                   let attachment = attachments.table(atTop: k) {
                    attachment.update(table: new[k])
                    continue
                }
                replaceBlocks(k..<(k + 1), with: [new[k]])
            }
        } else {
            replaceBlocks(oldMid, with: Array(new[newMid]))
        }
        relocate()
        attachments.reindex(blocks: blocks, root: root)
    }

    private func replaceBlocks(_ range: Range<Int>, with nodes: [PMNode]) {
        let start = range.lowerBound < blocks.count ? blocks[range.lowerBound].location : storage.length
        let end = range.upperBound < blocks.count ? blocks[range.upperBound].location : storage.length
        let out = NSMutableAttributedString()
        var rendered: [RenderedBlock] = []
        for (i, node) in nodes.enumerated() {
            let (text, lines) = renderer.render(node, topIndex: range.lowerBound + i)
            rendered.append(RenderedBlock(location: start + out.length, length: text.length, lines: lines))
            out.append(text)
        }
        applying { storage.replaceCharacters(in: NSRange(location: start, length: end - start), with: out) }
        blocks.replaceSubrange(range, with: rendered)
    }

    private func relocate() {
        var location = 0
        for i in blocks.indices {
            blocks[i].location = location
            location += blocks[i].length
        }
    }

    /// Re-reads one top-level block (after another view of the same document edited inside it).
    private func refreshTopBlock(_ index: Int) {
        guard let scope, index < root.children.count, let node = try? document.yrs.node(at: scope + [index]) else {
            refreshAll()
            return
        }
        var newRoot = root
        newRoot.update(at: [index]) { $0 = node }
        apply(newRoot)
    }

    /// Re-reads only the node at `relative` (a cell editor typed in one cell: the main editor
    /// re-reads that cell, not the whole table).
    private func refreshNode(at relative: [Int]) {
        guard let scope, relative.count > 1, root[path: relative] != nil,
              let node = try? document.yrs.node(at: scope + relative) else {
            relative.first.map(refreshTopBlock)
            return
        }
        var newRoot = root
        newRoot.update(at: relative) { $0 = node }
        apply(newRoot)
    }

    /// Re-reads the given top-level blocks (the main editor after a scoped remote change).
    private func refreshTopBlocks(_ indexes: Set<Int>) {
        guard !indexes.isEmpty else { return }
        var newRoot = root
        for i in indexes.sorted() {
            guard i < root.children.count, let node = try? document.yrs.node(at: [i]) else {
                refreshAll()
                return
            }
            newRoot.update(at: [i]) { $0 = node }
        }
        apply(newRoot)
    }

    /// Times the buffer was found out of step with the block table and re-rendered from Yjs.
    public private(set) var repairs = 0

    /// A cheap invariant before every partial re-render or command: the block table must cover the
    /// buffer exactly. If something changed the buffer behind the bridge's back (a text system path
    /// that skipped `shouldChangeText`), partial updates would land at wrong offsets, so re-render
    /// everything from Yjs instead. Returns false when it had to repair.
    @discardableResult
    func repairIfNeeded() -> Bool {
        let covered = blocks.last.map { $0.location + $0.length } ?? 0
        guard covered != storage.length else { return true }
        repairs += 1
        logger.fault("Buffer out of step (\(covered) vs \(self.storage.length)); re-rendering from Yjs")
        let selection = selectedRange
        try? reload()
        let limit = max(storage.length - 1, 0)
        textView.setSelectedRange(NSRange(location: min(selection.location, limit), length: 0))
        return false
    }

    /// How many times the whole scope was re-read from Yjs (diagnostics: remote updates should
    /// usually re-read only the blocks they touched).
    public private(set) var fullRereads = 0

    func refreshAll() {
        guard let scope else { return }
        fullRereads += 1
        do { apply(try document.yrs.node(at: scope)) } catch {
            logger.error("Refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Mapping buffer offsets and tree positions

    struct LineRef {
        var block: Int
        var line: Int
        var start: Int
        var info: RenderedLine
    }

    /// Index of a line in the whole scope's line list (structural commands only: O(blocks)).
    func flatIndex(_ ref: LineRef) -> Int {
        blocks[..<ref.block].reduce(0) { $0 + $1.lines.count } + ref.line
    }

    private func blockIndex(containing offset: Int) -> Int? {
        guard !blocks.isEmpty else { return nil }
        var lo = 0, hi = blocks.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if blocks[mid].location <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func lineRef(at offset: Int) -> LineRef? {
        let offset = min(max(offset, 0), max(storage.length - 1, 0))
        guard let b = blockIndex(containing: offset) else { return nil }
        let block = blocks[b]
        for (l, line) in block.lines.enumerated() {
            let start = block.location + line.offset
            if offset >= start && offset <= start + line.length {
                return LineRef(block: b, line: l, start: start, info: line)
            }
        }
        return nil
    }

    /// The textblock position at a buffer offset (relative to the scope), or nil on a leaf line.
    public func position(at offset: Int) -> TextPosition? {
        guard let ref = lineRef(at: offset), ref.info.isTextblock else { return nil }
        return TextPosition(block: [ref.block] + ref.info.path, offset: min(offset - ref.start, ref.info.length))
    }

    public func offset(for position: TextPosition) -> Int? {
        guard let b = position.block.first, blocks.indices.contains(b) else { return nil }
        let inner = Array(position.block.dropFirst())
        guard let line = blocks[b].lines.first(where: { $0.path == inner }) else { return nil }
        return blocks[b].location + line.offset + min(max(position.offset, 0), line.length)
    }

    func linePoint(at offset: Int) -> LinePoint? {
        guard let ref = lineRef(at: offset) else { return nil }
        return LinePoint(line: flatIndex(ref), offset: min(offset - ref.start, ref.info.length))
    }

    var flatLines: (paths: [[Int]], isTextblock: [Bool]) {
        var paths: [[Int]] = [], kinds: [Bool] = []
        for (b, block) in blocks.enumerated() {
            for line in block.lines {
                paths.append([b] + line.path)
                kinds.append(line.isTextblock)
            }
        }
        return (paths, kinds)
    }

    // MARK: Selection

    public var selectedRange: NSRange { textView.selectedRange() }

    public func select(_ range: NSRange) {
        textView.setSelectedRange(range)
    }

    func setCaret(_ position: TextPosition?) {
        guard let position, let offset = offset(for: position) else { return }
        textView.setSelectedRange(NSRange(location: offset, length: 0))
        updateTypingAttributes()
    }

    /// Typing attributes follow the caret, so even marked text looks right before it commits.
    func updateTypingAttributes() {
        let range = selectedRange
        guard let pos = position(at: range.location), let block = root[path: pos.block],
              let lineEnd = offset(for: TextPosition(block: pos.block, offset: block.inlineLength)),
              lineEnd < storage.length else { return }
        var attrs = storage.attributes(at: lineEnd, effectiveRange: nil)
        attrs[.attachment] = nil
        let marks = storedMarks ?? typingMarks(at: pos, replacing: range.length)
        let blockFont = (attrs[.font] as? NSFont) ?? .systemFont(ofSize: renderer.theme.baseSize)
        renderer.theme.apply(marks: marks, to: &attrs, blockFont: blockFont)
        textView.typingAttributes = attrs
    }

    func typingMarks(at pos: TextPosition, replacing length: Int) -> [PMMark] {
        guard let block = root[path: pos.block], block.type != "codeBlock" else { return [] }
        let offset = length > 0 ? pos.offset + 1 : pos.offset
        return Inline.marks(at: offset, in: block.children)
    }

    // MARK: EditorDocumentObserver

    /// An input method's composition, or Writing Tools at work: remote changes wait for either.
    public var isComposing: Bool { textView.hasMarkedText() || textView.isWritingToolsActive }

    func documentWillChange(scope changed: [Int]?) {
        // A local edit elsewhere (another top-level block, another cell) can't move this view.
        guard overlaps(changed) else { savedSelection = nil; return }
        let range = selectedRange
        guard let scope, let a = position(at: range.location), let h = position(at: NSMaxRange(range)) else {
            savedSelection = nil
            return
        }
        do {
            let anchor = try document.yrs.anchorJSON(for: TextPosition(block: scope + a.block, offset: a.offset), assoc: 0)
            let head = try document.yrs.anchorJSON(for: TextPosition(block: scope + h.block, offset: h.offset), assoc: 0)
            savedSelection = (anchor, head, range)
        } catch {
            savedSelection = (anchor: "", head: "", fallback: range)
        }
    }

    func documentDidChange(scope changed: [Int]?, origin: AnyObject?) {
        guard let scope, overlaps(changed) else { return }
        if !repairIfNeeded() {
            // Already re-rendered from Yjs.
        } else if let changed, changed.count > scope.count, Array(changed.prefix(scope.count)) == scope {
            refreshNode(at: Array(changed.dropFirst(scope.count)))
        } else if changed == nil, let touched = document.lastChangedTopLevel {
            // A remote update or undo: re-read only the top-level blocks it touched.
            if scope.isEmpty {
                refreshTopBlocks(touched)
            } else if let top = scope.first, touched.contains(top) {
                refreshAll()
            }
        } else {
            refreshAll()
        }
        restoreSelection()
        afterChange()
    }

    private func restoreSelection() {
        guard let saved = savedSelection, let scope else { return }
        savedSelection = nil
        func resolve(_ json: String) -> Int? {
            guard !json.isEmpty, let pos = try? document.yrs.resolveAnchor(json: json),
                  pos.block.starts(with: scope) else { return nil }
            return offset(for: TextPosition(block: Array(pos.block.dropFirst(scope.count)), offset: pos.offset))
        }
        let limit = max(storage.length - 1, 0)
        if let a = resolve(saved.anchor), let h = resolve(saved.head) {
            textView.setSelectedRange(NSRange(location: min(a, h), length: abs(h - a)))
        } else {
            textView.setSelectedRange(NSRange(location: min(saved.fallback.location, limit), length: 0))
        }
        updateTypingAttributes()
    }

    // MARK: Edits from the text view

    /// Every change to the buffer comes through here (`shouldChangeText`).
    func shouldChange(in range: NSRange, replacement: String?) -> Bool {
        if applyingDepth > 0 { return true }
        guard let replacement else { return true }
        if document.isReadOnly { return false }
        if textView.isSettingMarkedText || textView.hasMarkedText() {
            return compositionChange(in: range, replacement: replacement)
        }
        lastInputRule = nil
        if let ref = inlineTarget(range, replacement) {
            if range.length == 0, applyInputRule(ref, at: range.location, typed: replacement) { return false }
            return inlineEdit(ref, range: range, replacement: replacement)
        }
        structuralReplace(range, with: replacement)
        return false
    }

    private func inlineTarget(_ range: NSRange, _ replacement: String) -> LineRef? {
        guard let ref = lineRef(at: range.location), ref.info.isTextblock,
              range.location >= ref.start, NSMaxRange(range) <= ref.start + ref.info.length,
              !replacement.contains("\n"), !replacement.contains("\r"),
              !replacement.contains(BlockRenderer.objectReplacement) else { return nil }
        if case .textblock(let type) = ref.info.kind, type != "codeBlock", replacement.contains(BlockRenderer.lineSeparator) {
            return nil
        }
        return ref
    }

    private func inlineEdit(_ ref: LineRef, range: NSRange, replacement: String) -> Bool {
        guard let scope else { return false }
        let path = [ref.block] + ref.info.path
        let offset = range.location - ref.start
        let isCode = root[path: path]?.type == "codeBlock"
        let text = isCode ? replacement.replacingOccurrences(of: BlockRenderer.lineSeparator, with: "\n") : replacement
        let marks = isCode ? [] : (storedMarks ?? typingMarks(at: TextPosition(block: path, offset: offset), replacing: range.length))
        do {
            let update = try document.yrs.replaceText(in: scope + path, from: offset, length: range.length, with: text, marks: marks)
            root.update(at: path) { block in
                var content = Inline.delete(block.children, from: offset, to: offset + range.length)
                if !text.isEmpty { content = Inline.insert([.text(text, marks: marks)], into: content, at: offset) }
                block.content = content.isEmpty ? nil : content
            }
            document.commit(update)
        } catch {
            logger.error("Inline edit failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        storedMarks = nil
        shift(ref, by: replacement.utf16.count - range.length)
        pendingRestyle = (NSRange(location: range.location, length: replacement.utf16.count), marks)
        document.didChangeLocally(scope: scope + [ref.block], origin: self)
        return true
    }

    private func shift(_ ref: LineRef, by delta: Int) {
        guard delta != 0 else { return }
        blocks[ref.block].length += delta
        blocks[ref.block].lines[ref.line].length += delta
        for l in (ref.line + 1)..<blocks[ref.block].lines.count { blocks[ref.block].lines[l].offset += delta }
        for b in (ref.block + 1)..<blocks.count { blocks[b].location += delta }
    }

    func didChangeText() {
        if let pending = pendingRestyle {
            pendingRestyle = nil
            restyle(pending.range, marks: pending.marks)
        }
        updateTypingAttributes()
        afterChange()
    }

    /// After any change to this view's buffer (typing, commands, remote updates, undo).
    func afterChange() {
        if !isCellEditor { existingFindClient?.invalidate() }
        if !commentQuotes.isEmpty { refreshCommentHighlights() }
        if embeds != nil { slashMenu.update() }
    }

    private func restyle(_ range: NSRange, marks: [PMMark]) {
        guard range.length > 0, let ref = lineRef(at: range.location) else { return }
        let lineEnd = ref.start + ref.info.length
        guard lineEnd < storage.length else { return }
        var attrs = storage.attributes(at: lineEnd, effectiveRange: nil)
        attrs[.attachment] = nil
        let blockFont = (attrs[.font] as? NSFont) ?? .systemFont(ofSize: renderer.theme.baseSize)
        renderer.theme.apply(marks: marks, to: &attrs, blockFont: blockFont)
        applying { storage.setAttributes(attrs, range: range) }
    }

    // MARK: Input methods

    private func compositionChange(in range: NSRange, replacement: String) -> Bool {
        guard let ref = lineRef(at: range.location), ref.info.isTextblock,
              NSMaxRange(range) <= ref.start + ref.info.length else { return false }
        if composition == nil { composition = (ref.block, ref.line) }
        shift(ref, by: replacement.utf16.count - range.length)
        return true
    }

    /// The input method committed (or cancelled): write the line's net change as one update.
    func compositionEnded() {
        guard let (b, l) = composition, !textView.hasMarkedText() else { return }
        composition = nil
        defer { document.compositionDidEnd() }
        guard let scope, blocks.indices.contains(b), blocks[b].lines.indices.contains(l) else { return }
        let line = blocks[b].lines[l]
        let path = [b] + line.path
        guard let node = root[path: path] else { return }
        let start = blocks[b].location + line.offset
        let buffer = Array((storage.string as NSString).substring(with: NSRange(location: start, length: line.length)).utf16)
        let model = Array(LineRenderer.plainText(node).utf16)
        var prefix = 0
        while prefix < min(buffer.count, model.count), buffer[prefix] == model[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(buffer.count, model.count) - prefix, buffer[buffer.count - 1 - suffix] == model[model.count - 1 - suffix] { suffix += 1 }
        let removed = model.count - prefix - suffix
        let inserted = String(decoding: buffer[prefix..<(buffer.count - suffix)], as: UTF16.self)
        guard removed > 0 || !inserted.isEmpty else { return }
        let isCode = node.type == "codeBlock"
        let text = isCode ? inserted.replacingOccurrences(of: BlockRenderer.lineSeparator, with: "\n") : inserted
        let marks = isCode ? [] : (storedMarks ?? typingMarks(at: TextPosition(block: path, offset: prefix), replacing: removed))
        do {
            let update = try document.yrs.replaceText(in: scope + path, from: prefix, length: removed, with: text, marks: marks)
            root.update(at: path) { block in
                var content = Inline.delete(block.children, from: prefix, to: prefix + removed)
                if !text.isEmpty { content = Inline.insert([.text(text, marks: marks)], into: content, at: prefix) }
                block.content = content.isEmpty ? nil : content
            }
            document.commit(update)
            storedMarks = nil
            restyle(NSRange(location: start + prefix, length: inserted.utf16.count), marks: marks)
            document.didChangeLocally(scope: scope + [b], origin: self)
        } catch {
            logger.error("Composition commit failed: \(error.localizedDescription, privacy: .public)")
            refreshAll()
        }
    }

    // MARK: Structural edits

    /// Runs a tree command over the scope, writes the difference to Yjs, re-renders what changed
    /// and places the caret. Each command is its own undo step.
    @discardableResult
    func run(_ command: (inout PMNode) -> TextPosition?) -> Bool {
        guard !document.isReadOnly, let scope else { return false }
        // A command while an input method is composing (a toolbar click, a menu shortcut): commit
        // the composition first, so the marked text isn't rewritten under the input method.
        if textView.hasMarkedText() { textView.unmarkText() }
        repairIfNeeded()
        var newRoot = root
        guard let caret = command(&newRoot) else { return false }
        Normalizer.normalize(&newRoot)
        do {
            document.breakUndoGroup()
            try document.write(scope: scope, old: root, new: newRoot)
            document.breakUndoGroup()
        } catch {
            logger.error("Command failed: \(error.localizedDescription, privacy: .public)")
            refreshAll()
            return false
        }
        storedMarks = nil
        apply(newRoot)
        setCaret(caret)
        document.didChangeLocally(scope: scope, origin: self)
        afterChange()
        return true
    }

    /// Replaces a buffer range that isn't a simple in-line edit (crosses lines, contains
    /// newlines, or touches a leaf): delete the span, then insert the text line by line.
    func structuralReplace(_ range: NSRange, with text: String) {
        if !text.isEmpty, lineWiseReplace(range, with: text) { return }
        guard let from = linePoint(at: range.location), let to = linePoint(at: NSMaxRange(range)) else { return }
        let (paths, kinds) = flatLines
        let marks = position(at: range.location).map { typingMarks(at: $0, replacing: range.length) } ?? []
        run { root in
            var caret = EditorCommands.deleteLines(&root, lines: paths, isTextblock: kinds, from: from, to: to)
            if caret == nil {
                // Empty selection on a leaf: a paragraph before or after it.
                guard !text.isEmpty, paths.indices.contains(from.line) else { return nil }
                caret = EditorCommands.paragraphBeside(&root, leaf: paths[from.line], after: from.offset > 0)
            }
            guard let start = caret else { return nil }
            if text.isEmpty { return start }
            let normalized = text.replacingOccurrences(of: BlockRenderer.objectReplacement, with: "")
            return EditorCommands.insertText(&root, normalized.replacingOccurrences(of: BlockRenderer.lineSeparator, with: "\n"),
                                             marks: marks, at: start)
        }
    }

    var caretPosition: TextPosition? {
        let range = selectedRange
        guard range.length == 0 else { return nil }
        return position(at: range.location)
    }

    /// Return.
    public func insertNewline() {
        let range = selectedRange
        if range.length > 0 {
            structuralReplace(range, with: "")
        }
        if let ref = lineRef(at: selectedRange.location), !ref.info.isTextblock {
            run { root in
                let paths = self.flatLines.paths
                return EditorCommands.paragraphBeside(&root, leaf: paths[self.flatIndex(ref)], after: self.selectedRange.location > ref.start)
            }
            return
        }
        guard let pos = caretPosition else { return }
        if let block = root[path: pos.block], pos.offset == block.inlineLength, isRuleContext(pos.block),
           let rule = InputRules.codeFenceOnReturn(LineRenderer.plainText(block), blockType: block.type) {
            run { EditorCommands.applyBlockRule(&$0, rule, at: pos) }
            return
        }
        run { EditorCommands.splitBlock(&$0, at: pos) }
    }

    /// Shift-Return: a hard break.
    public func insertHardBreak() {
        guard let pos = caretPosition, root[path: pos.block]?.type != "codeBlock" else { insertNewline(); return }
        run { EditorCommands.insertInline(&$0, [PMNode(type: "hardBreak")], at: pos) }
    }

    /// Backspace at the start of a line. Returns false when the text view should handle it.
    public func deleteBackwardAtLineStart() -> Bool {
        let range = selectedRange
        guard range.length == 0, let ref = lineRef(at: range.location), range.location == ref.start else { return false }
        if !ref.info.isTextblock {
            // Caret before a leaf: delete the line before it, if it's a leaf too; else move up.
            textView.setSelectedRange(NSRange(location: max(ref.start - 1, 0), length: 0))
            return true
        }
        let pos = TextPosition(block: [ref.block] + ref.info.path, offset: 0)
        if run({ EditorCommands.joinBackward(&$0, at: pos) }) { return true }
        // Nothing to join (start of a cell, after a table): just move up.
        if ref.start > 0 { textView.setSelectedRange(NSRange(location: ref.start - 1, length: 0)) }
        return true
    }

    /// Delete at the end of a line.
    public func deleteForwardAtLineEnd() -> Bool {
        let range = selectedRange
        guard range.length == 0, let ref = lineRef(at: range.location), ref.info.isTextblock,
              range.location == ref.start + ref.info.length else { return false }
        let pos = TextPosition(block: [ref.block] + ref.info.path, offset: ref.info.length)
        _ = run { EditorCommands.joinForward(&$0, at: pos) }
        return true
    }

    /// Tab / Shift-Tab in a list item. Returns false outside lists.
    public func indent(_ inward: Bool) -> Bool {
        guard let pos = position(at: selectedRange.location), EditorCommands.enclosingItem(root, pos.block) != nil else {
            if let cell, let attachment = cell.attachment {
                attachment.focusCell(after: cell.row, cell.column, forward: inward)
                return true
            }
            return false
        }
        let offsetInLine = pos.offset
        let length = selectedRange.length
        let done = run { inward ? EditorCommands.sinkListItem(&$0, at: pos) : EditorCommands.liftListItem(&$0, at: pos) }
        if done, length > 0 { textView.setSelectedRange(NSRange(location: selectedRange.location, length: length)) }
        _ = offsetInLine
        return true
    }

    /// Paste and drops of plain text.
    public func paste(_ text: String) {
        pasteText(text)
    }

    // MARK: Formatting commands (toolbar, Format menu)

    public func setHeading(_ level: Int?) {
        guard let pos = position(at: selectedRange.location) else { return }
        run { root in
            if let level {
                EditorCommands.setBlockType(&root, "heading", attrs: ["level": .number(Double(level))], at: pos.block)
            } else {
                EditorCommands.setBlockType(&root, "paragraph", attrs: nil, at: pos.block)
            }
            return pos
        }
    }

    public func setCodeBlock() {
        guard let pos = position(at: selectedRange.location) else { return }
        run { root in
            EditorCommands.setBlockType(&root, "codeBlock", attrs: nil, at: pos.block)
            return pos
        }
    }

    public func toggleList(_ type: DocSchema.Node) {
        guard let pos = position(at: selectedRange.location) else { return }
        run { EditorCommands.toggleList(&$0, type, at: pos) }
    }

    public func toggleMark(_ mark: PMMark) {
        let range = selectedRange
        if range.length == 0 {
            guard let pos = position(at: range.location) else { return }
            var marks = storedMarks ?? typingMarks(at: pos, replacing: 0)
            if marks.contains(where: { $0.type == mark.type }) { marks.removeAll { $0.type == mark.type } }
            else if mark.type == "code" { marks = [mark] }
            else { marks.append(mark) }
            storedMarks = marks
            updateTypingAttributes()
            return
        }
        guard let a = position(at: range.location) ?? nextTextPosition(after: range.location),
              let b = position(at: NSMaxRange(range)) ?? previousTextPosition(before: NSMaxRange(range)) else { return }
        run { root in
            EditorCommands.toggleMark(&root, mark, from: a, to: b)
            return a
        }
        textView.setSelectedRange(range)
    }

    func nextTextPosition(after offset: Int) -> TextPosition? {
        var o = offset
        while o < storage.length { if let p = position(at: o) { return p }; o += 1 }
        return nil
    }

    func previousTextPosition(before offset: Int) -> TextPosition? {
        var o = offset
        while o >= 0 { if let p = position(at: o) { return p }; o -= 1 }
        return nil
    }

    /// Toggles the task item whose checkbox is on the line at `characterIndex`.
    @discardableResult
    public func toggleTask(atCharacterIndex characterIndex: Int) -> Bool {
        guard let pos = position(at: characterIndex), let item = EditorCommands.enclosingItem(root, pos.block),
              root[path: item]?.type == "taskItem" else { return false }
        let selection = selectedRange
        let done = run { root in EditorCommands.toggleTask(&root, itemPath: item) ? pos : nil }
        textView.setSelectedRange(selection)
        return done
    }

    public func insertBlock(_ node: PMNode) {
        guard let pos = position(at: selectedRange.location) ?? previousTextPosition(before: selectedRange.location) else { return }
        run { EditorCommands.insertBlock(&$0, node, at: pos) }
    }

    public func insertEmbed(url: String, label: String?) {
        var attrs: [String: ILDocModel.JSONValue] = ["url": .string(url)]
        if let label { attrs["label"] = .string(label) }
        insertBlock(PMNode(type: "ilEmbed", attrs: attrs))
    }

    public func insertTable(rows: Int, columns: Int) {
        insertBlock(Tables.newTable(rows: rows, columns: columns))
    }

    /// Runs a table structure command on the table at `path` (relative to this scope).
    @discardableResult
    func runTableCommand(at path: [Int], _ transform: @escaping (inout PMNode) -> Bool) -> Bool {
        let selection = selectedRange
        let done = run { root in
            guard root[path: path]?.type == "table" else { return nil }
            var ok = false
            root.update(at: path) { ok = transform(&$0) }
            guard ok else { return nil }
            return self.position(at: min(selection.location, max(self.storage.length - 1, 0)))
                ?? root.firstTextblockPath().map { TextPosition(block: $0, offset: 0) }
        }
        return done
    }

    // MARK: Undo

    public func undo() { document.undo() }
    public func redo() { document.redo() }

    // MARK: Diagnostics

    /// Checks that the cached tree equals Yjs and the buffer equals a fresh render (tests run it
    /// after every step; debug builds could after every edit). Returns a description of the
    /// first mismatch, or nil.
    public func consistencyProblem() -> String? {
        guard let scope else { return "scope is gone" }
        guard let model = try? document.yrs.node(at: scope) else { return "can't read the model" }
        if model != root { return "cached tree differs from Yjs" }
        var expected = ""
        for (i, block) in root.children.enumerated() {
            expected += renderer.render(block, topIndex: i).0.string
        }
        if expected != storage.string {
            return "buffer differs from a fresh render:\n  buffer:   \(storage.string.debugDescription)\n  expected: \(expected.debugDescription)"
        }
        var location = 0
        for block in blocks {
            if block.location != location { return "block table out of step at \(location)" }
            location += block.length
        }
        if location != storage.length { return "block table length \(location) != buffer \(storage.length)" }
        return nil
    }

    public var text: String { storage.string }
    public var tree: PMNode { root }
}

// MARK: - NSTextViewDelegate

extension DocumentModelBridge: NSTextViewDelegate {
    public func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange oldRange: NSRange,
                         toCharacterRange newRange: NSRange) -> NSRange {
        // The caret can't sit after the final "\n" (there is no line there).
        let length = storage.length
        guard length > 0, newRange.location >= length else { return newRange }
        return NSRange(location: length - 1, length: 0)
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        guard applyingDepth == 0, !textView.hasMarkedText() else { return }
        if pendingRestyle == nil { storedMarks = nil }
        updateTypingAttributes()
        let range = selectedRange
        onSelectionChange?(position(at: range.location), position(at: NSMaxRange(range)))
        if embeds != nil { slashMenu.update() }
        if onSendSelection != nil { updateSelectionBubble() }
        updateCodeLanguagePicker()
        onSelectionChanged?()
    }
}
