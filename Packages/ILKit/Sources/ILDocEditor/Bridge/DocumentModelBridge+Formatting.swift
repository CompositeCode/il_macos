import AppKit
import ILCore
import ILDocModel

/// The formatting toolbar and Format menu (spec 7.3) against the Yjs editor: the same
/// `MarkdownAction`s the Markdown editor uses, run as tree commands.
extension DocumentModelBridge {

    // MARK: Actions

    /// Runs a toolbar / Format menu action. `.link` asks the host for a URL (`onRequestLink`).
    public func perform(_ action: MarkdownAction) {
        guard !document.isReadOnly else { return }
        switch action {
        case .heading1, .heading2, .heading3:
            let level = action == .heading1 ? 1 : action == .heading2 ? 2 : 3
            setHeading(isActive(action) ? nil : level)
        case .bold: toggleMark(PMMark(.bold))
        case .italic: toggleMark(PMMark(.italic))
        case .strikethrough: toggleMark(PMMark(.strike))
        case .inlineCode: toggleMark(PMMark(.code))
        case .link: onRequestLink?()
        case .quote: toggleBlockquote()
        case .bulletList: toggleList(.bulletList)
        case .numberedList: toggleList(.orderedList)
        case .taskList: toggleList(.taskList)
        case .codeBlock: if isActive(.codeBlock) { setHeading(nil) } else { setCodeBlock() }
        case .rule: insertBlock(PMNode(.horizontalRule))
        case .table: insertTable(rows: 3, columns: 3)
        }
    }

    /// Whether the toolbar shows `action` as on at the caret (or the selection's start).
    public func isActive(_ action: MarkdownAction) -> Bool {
        guard let pos = position(at: selectedRange.location) ?? nextTextPosition(after: selectedRange.location),
              let block = root[path: pos.block] else { return false }
        let level = Int(block.attrs?["level"]?.numberValue ?? 0)
        func hasMark(_ type: String) -> Bool { activeMarks(at: pos).contains { $0.type == type } }
        func inList(_ type: String) -> Bool {
            guard let item = EditorCommands.enclosingItem(root, pos.block) else { return false }
            return root[path: Array(item.dropLast())]?.type == type
        }
        switch action {
        case .heading1: return block.type == "heading" && level == 1
        case .heading2: return block.type == "heading" && level == 2
        case .heading3: return block.type == "heading" && level == 3
        case .bold: return hasMark("bold")
        case .italic: return hasMark("italic")
        case .strikethrough: return hasMark("strike")
        case .inlineCode: return hasMark("code")
        case .link: return hasMark("link")
        case .quote: return EditorCommands.enclosingQuote(root, pos.block) != nil
        case .bulletList: return inList("bulletList")
        case .numberedList: return inList("orderedList")
        case .taskList: return inList("taskList")
        case .codeBlock: return block.type == "codeBlock"
        case .rule, .table: return false
        }
    }

    /// Marks at the caret (stored marks first) or of the selection's first character.
    func activeMarks(at pos: TextPosition) -> [PMMark] {
        if selectedRange.length == 0 { return storedMarks ?? typingMarks(at: pos, replacing: 0) }
        return typingMarks(at: pos, replacing: 1)
    }

    public func toggleBlockquote() {
        guard let pos = position(at: selectedRange.location) else { return }
        run { EditorCommands.toggleBlockquote(&$0, at: pos) }
    }

    // MARK: Links

    /// The link under the caret or at the start of the selection.
    public func linkAtSelection() -> String? {
        guard let pos = position(at: selectedRange.location), let block = root[path: pos.block] else { return nil }
        let probe = selectedRange.length > 0 ? pos.offset + 1 : pos.offset
        return Inline.markRange(block.children, at: min(probe, block.inlineLength), type: "link")?
            .mark.attrs?["href"]?.stringValue
    }

    /// ⌘K: sets the selection's link, edits (or with `nil` removes) the link around the caret, or
    /// with an empty selection outside a link inserts `text` (default: the URL) as a link.
    public func setLink(_ href: String?, text: String? = nil) {
        let range = selectedRange
        guard let caret = position(at: range.location) else { return }
        let mark = href.flatMap { $0.isEmpty ? nil : EditorCommands.linkMark(href: $0) }
        if range.length > 0 {
            guard let end = position(at: NSMaxRange(range)) ?? previousTextPosition(before: NSMaxRange(range)) else { return }
            run { root in
                EditorCommands.setMark(&root, type: "link", mark, from: caret, to: end)
                return end
            }
            textView.setSelectedRange(range)
            return
        }
        if let block = root[path: caret.block], let existing = Inline.markRange(block.children, at: caret.offset, type: "link") {
            run { root in
                EditorCommands.setMark(&root, type: "link", mark,
                                       from: TextPosition(block: caret.block, offset: existing.range.lowerBound),
                                       to: TextPosition(block: caret.block, offset: existing.range.upperBound))
                return caret
            }
            return
        }
        guard let mark, let href else { return }
        let label = (text?.isEmpty == false ? text : nil) ?? href
        let marks = (typingMarks(at: caret, replacing: 0).filter { $0.type != "link" && $0.type != "code" }) + [mark]
        run { EditorCommands.insertInline(&$0, [.text(label, marks: marks)], at: caret) }
    }

    // MARK: Images

    /// Inserts an inline image at the caret (after an upload with `purpose: "document"`).
    public func insertImage(src: String, alt: String) {
        guard let pos = position(at: selectedRange.location) ?? previousTextPosition(before: selectedRange.location) else { return }
        var attrs: [String: ILDocModel.JSONValue] = ["src": .string(src)]
        if !alt.isEmpty { attrs["alt"] = .string(alt) }
        run { EditorCommands.insertInline(&$0, [PMNode(type: "image", attrs: attrs)], at: pos) }
    }

    // MARK: Moving blocks

    /// Move Block Up / Down: the list item around the caret, or the top-level block.
    @discardableResult
    public func moveBlock(up: Bool) -> Bool {
        guard let pos = position(at: selectedRange.location) else { return false }
        let path = EditorCommands.movableBlock(root, pos.block)
        guard let index = path.last else { return false }
        let parent = Array(path.dropLast())
        let selection = selectedRange.length
        let done = run { root in
            guard let moved = EditorCommands.moveChild(&root, parent: parent, from: index, to: up ? index - 1 : index + 2) else { return nil }
            var block = pos.block
            block[path.count - 1] = moved
            return TextPosition(block: block, offset: pos.offset)
        }
        if done, selection > 0 { textView.setSelectedRange(NSRange(location: selectedRange.location, length: selection)) }
        return done
    }

    /// Drag to move: the top-level block at `from` goes before the block now at `to` (0...count).
    @discardableResult
    public func moveTopBlock(from: Int, to: Int) -> Bool {
        run { root in
            guard let moved = EditorCommands.moveChild(&root, parent: [], from: from, to: to) else { return nil }
            if let first = root.children[moved].firstTextblockPath() { return TextPosition(block: [moved] + first, offset: 0) }
            let next = moved + 1 < root.children.count ? moved + 1 : moved
            return root.children[next].firstTextblockPath().map { TextPosition(block: [next] + $0, offset: 0) }
                ?? root.firstTextblockPath().map { TextPosition(block: $0, offset: 0) }
        }
    }

    /// Deletes the top-level block at `index` (an embed card's Remove).
    @discardableResult
    public func removeTopBlock(_ index: Int) -> Bool {
        run { root in
            guard root.children.indices.contains(index) else { return nil }
            root.remove(at: [index])
            Normalizer.normalize(&root)
            let at = min(index, root.children.count - 1)
            return root.children[at].firstTextblockPath().map { TextPosition(block: [at] + $0, offset: 0) }
                ?? root.firstTextblockPath().map { TextPosition(block: $0, offset: 0) }
        }
    }

    // MARK: Text of the selection and the document

    /// The selection as plain text (hard breaks as newlines, attachments dropped): comment quotes.
    public var selectedPlainText: String {
        let range = selectedRange
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return "" }
        return Self.plain((storage.string as NSString).substring(with: range))
    }

    static func plain(_ buffer: String) -> String {
        buffer.replacingOccurrences(of: BlockRenderer.lineSeparator, with: "\n")
            .replacingOccurrences(of: BlockRenderer.objectReplacement, with: "")
    }

    /// The whole buffer as plain text (to tell whether a comment's quote is still there).
    public var plainText: String { Self.plain(storage.string) }

    /// The selected part of the tree, as top-level blocks (copy, Send selection…).
    public func selectedSlice() -> PMNode? {
        let range = selectedRange
        guard range.length > 0,
              let a = position(at: range.location) ?? nextTextPosition(after: range.location),
              let b = position(at: NSMaxRange(range)) ?? previousTextPosition(before: NSMaxRange(range)) else { return nil }
        return Self.slice(root, from: a, to: b)
    }

    /// The tree between two positions: top-level blocks outside are dropped and the end blocks
    /// trimmed. Lists and quotes at the ends keep their structure.
    static func slice(_ root: PMNode, from a: TextPosition, to b: TextPosition) -> PMNode {
        var (a, b) = (a, b)
        if TextPosition.precedes(b, a) { swap(&a, &b) }
        var copy = root
        guard let bTop = b.block.first, let aTop = a.block.first, copy.children.indices.contains(bTop) else { return PMNode(type: "doc") }
        copy.content = Array(copy.children[...bTop])
        let endBlock = copy.children[bTop]
        if let lastRel = endBlock.isTextblock ? [] : endBlock.lastTextblockPath() {
            let last = [bTop] + lastRel
            let length = copy[path: last]?.inlineLength ?? 0
            if last != b.block || b.offset < length {
                _ = EditorCommands.deleteRange(&copy, from: b, to: TextPosition(block: last, offset: length))
            }
        }
        copy.content = Array(copy.children[aTop...])
        var start = a
        start.block[0] -= aTop
        if let firstRel = copy.firstTextblockPath() {
            if firstRel == start.block {
                copy.update(at: firstRel) { $0.content = Inline.split($0.children, at: start.offset).1 }
            } else {
                _ = EditorCommands.deleteRange(&copy, from: TextPosition(block: firstRel, offset: 0), to: start)
            }
        }
        Normalizer.normalize(&copy)
        return copy
    }

    /// The selection as Markdown (Send selection…), or the plain text if it's within one line.
    public var selectedMarkdown: String {
        guard let slice = selectedSlice() else { return "" }
        return MarkdownSerializer.markdown(slice).trimmingCharacters(in: .newlines)
    }

    /// The scope as Markdown (preview, versions diff, print, size guard).
    public var markdown: String { MarkdownSerializer.markdown(root) }
}
