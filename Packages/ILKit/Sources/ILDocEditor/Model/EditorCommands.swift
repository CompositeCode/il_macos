import Foundation
import ILDocModel

/// The block-level editing commands of the website's editor (Tiptap/ProseMirror), as pure
/// transforms of a ProseMirror tree. `root` is the editing scope: the `doc`, or a table cell for a
/// cell editor. Each command returns the caret afterwards, or `nil` when it doesn't apply.
///
/// Typing inside one textblock does not come through here: the bridge writes it straight to
/// the `Y.XmlText` at the caret, so concurrent typing merges character by character.
public enum EditorCommands {

    // MARK: Return

    /// Return: in a list item, `splitListItem` (an empty item is lifted out instead); in a code
    /// block, a newline; otherwise `splitBlock` (splitting a heading at its end gives a paragraph).
    public static func splitBlock(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], block.isTextblock, let index = pos.block.last else { return nil }
        let parentPath = Array(pos.block.dropLast())
        guard let parent = root[path: parentPath] else { return nil }

        if block.type == "codeBlock" {
            // Tiptap's `exitOnTripleEnter`: Return at the end after two empty lines leaves the block.
            let text = block.textContent
            if pos.offset == block.inlineLength, text.hasSuffix("\n\n") {
                let kept = String(text.dropLast(2))
                root.update(at: pos.block) { $0.content = kept.isEmpty ? nil : [.text(kept)] }
                root.insert([PMNode(type: "paragraph")], at: parentPath + [index + 1])
                return TextPosition(block: parentPath + [index + 1], offset: 0)
            }
            return insertInline(&root, [.text("\n")], at: pos)
        }
        if parent.isListItem, index == 0 {
            if block.children.isEmpty { return liftListItem(&root, at: pos) }
            let (head, tail) = Inline.split(block.children, at: pos.offset)
            var kept = parent
            kept.content = [PMNode(type: block.type, attrs: block.attrs, content: head)]
            let newItem = PMNode(type: parent.type, attrs: parent.type == "taskItem" ? ["checked": false] : nil,
                                 content: [PMNode(type: "paragraph", content: tail)] + parent.children.dropFirst())
            root.replace(at: parentPath, with: [kept, newItem])
            var itemPath = parentPath
            itemPath[itemPath.count - 1] += 1
            return TextPosition(block: itemPath + [0], offset: 0)
        }
        let (head, tail) = Inline.split(block.children, at: pos.offset)
        let atEnd = pos.offset >= block.inlineLength
        let newType = block.type == "heading" && atEnd ? "paragraph" : block.type
        let first = PMNode(type: block.type, attrs: block.attrs, content: head)
        let second = PMNode(type: newType, attrs: newType == block.type ? block.attrs : nil, content: tail)
        root.replace(at: pos.block, with: [first, second])
        return TextPosition(block: parentPath + [index + 1], offset: 0)
    }

    // MARK: Backspace / Delete at block boundaries

    /// Backspace at the start of a textblock (ProseMirror `joinBackward` with Tiptap's list keymap).
    public static func joinBackward(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        guard pos.offset == 0, let block = root[path: pos.block], block.isTextblock, let index = pos.block.last else { return nil }
        let parentPath = Array(pos.block.dropLast())
        guard let parent = root[path: parentPath] else { return nil }

        if parent.isListItem, index == 0, let itemIndex = parentPath.last {
            if itemIndex == 0 { return liftListItem(&root, at: pos) }
            // Join into the previous item: its last textblock gets this paragraph's content.
            let listPath = Array(parentPath.dropLast())
            let previousPath = listPath + [itemIndex - 1]
            guard let previous = root[path: previousPath], let lastRel = previous.lastTextblockPath(),
                  let target = previous[path: lastRel] else { return nil }
            let caret = TextPosition(block: previousPath + lastRel, offset: target.inlineLength)
            root.update(at: previousPath + lastRel) { $0.content = joined($0, block.children) }
            root.update(at: previousPath) { $0.content = $0.children + parent.children.dropFirst() }
            root.remove(at: parentPath)
            return caret
        }
        if parent.type == "blockquote", index == 0 {
            // Lift the first paragraph out of the quote.
            var quote = parent
            quote.content = Array(parent.children.dropFirst())
            root.replace(at: parentPath, with: quote.children.isEmpty ? [block] : [block, quote])
            return TextPosition(block: parentPath, offset: 0)
        }
        if index == 0 {
            // At the start of a cell or of the document: a heading or code block becomes a paragraph.
            guard block.type != "paragraph", !parent.isCell else { return nil }
            setBlockType(&root, "paragraph", attrs: nil, at: pos.block)
            return pos
        }
        let previousPath = parentPath + [index - 1]
        guard let previous = root[path: previousPath] else { return nil }
        if previous.isBlockLeaf {
            root.remove(at: previousPath)
            return TextPosition(block: previousPath, offset: 0)
        }
        if previous.isTextblock {
            if previous.children.isEmpty, previous.type == "paragraph" {
                root.remove(at: previousPath)
                return TextPosition(block: previousPath, offset: 0)
            }
            let caret = TextPosition(block: previousPath, offset: previous.inlineLength)
            root.update(at: previousPath) { $0.content = joined($0, block.children) }
            root.remove(at: pos.block)
            return caret
        }
        if previous.type == "table" { return nil }
        // A list or quote: join into its last textblock.
        guard let lastRel = previous.lastTextblockPath(), let target = previous[path: lastRel] else { return nil }
        let caret = TextPosition(block: previousPath + lastRel, offset: target.inlineLength)
        root.update(at: previousPath + lastRel) { $0.content = joined($0, block.children) }
        root.remove(at: pos.block)
        Normalizer.normalize(&root)
        return caret
    }

    /// Delete at the end of a textblock: deletes the boundary to the next textblock.
    public static func joinForward(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], pos.offset == block.inlineLength else { return nil }
        let lines = root.linePaths()
        guard let i = lines.firstIndex(of: pos.block), i + 1 < lines.count else { return nil }
        let next = lines[i + 1]
        if root[path: next]?.isBlockLeaf == true {
            root.remove(at: next)
            Normalizer.normalize(&root)
            return pos
        }
        return deleteRange(&root, from: pos, to: TextPosition(block: next, offset: 0))
    }

    private static func joined(_ target: PMNode, _ content: [PMNode]) -> [PMNode] {
        let added = target.type == "codeBlock" ? Inline.plain(content) : content
        return PMNode(type: "x", content: target.children + added).normalized().children
    }

    // MARK: Ranges

    /// Deletes from `a` to `b` (document order), across blocks: `a`'s block keeps its head and
    /// gets `b`'s tail; everything between goes, and emptied containers are removed.
    public static func deleteRange(_ root: inout PMNode, from a: TextPosition, to b: TextPosition) -> TextPosition {
        var (a, b) = (a, b)
        if TextPosition.precedes(b, a) { swap(&a, &b) }
        if a.block == b.block {
            root.update(at: a.block) { $0.content = Inline.delete($0.children, from: a.offset, to: b.offset) }
            return a
        }
        guard let first = root[path: a.block], let last = root[path: b.block] else { return a }
        let tail = Inline.split(last.children, at: b.offset).1
        let lines = root.linePaths()
        guard let i = lines.firstIndex(of: a.block), let j = lines.firstIndex(of: b.block), i < j else { return a }
        for path in lines[(i + 1)...j].reversed() { root.remove(at: path) }
        let head = Inline.split(first.children, at: a.offset).0
        root.update(at: a.block) { block in
            block.content = PMNode(type: "x", content: head + (block.type == "codeBlock" ? Inline.plain(tail) : tail)).normalized().children
        }
        Normalizer.normalize(&root, prune: true)
        return a
    }

    /// Inserts inline content at the caret (one textblock).
    public static func insertInline(_ root: inout PMNode, _ nodes: [PMNode], at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], block.isTextblock else { return nil }
        let content = block.type == "codeBlock" ? Inline.plain(nodes) : nodes
        root.update(at: pos.block) { $0.content = Inline.insert(content, into: $0.children, at: pos.offset) }
        return TextPosition(block: pos.block, offset: pos.offset + Inline.size(content))
    }

    /// Paste or a multi-line replacement: each line after the first splits the block (so pasting
    /// into a list makes list items, as on the website).
    public static func insertText(_ root: inout PMNode, _ text: String, marks: [PMMark], at pos: TextPosition) -> TextPosition? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var caret = pos
        for (i, line) in lines.enumerated() {
            if i > 0 {
                if root[path: caret.block]?.type == "codeBlock" {
                    guard let next = insertInline(&root, [.text("\n")], at: caret) else { return nil }
                    caret = next
                } else {
                    guard let next = splitBlockKeepingEmptyItems(&root, at: caret) else { return nil }
                    caret = next
                }
            }
            if !line.isEmpty {
                guard let next = insertInline(&root, [.text(line, marks: marks)], at: caret) else { return nil }
                caret = next
            }
        }
        return caret
    }

    /// `splitBlock`, except an empty list item is split rather than lifted (pasting blank lines).
    private static func splitBlockKeepingEmptyItems(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], let parent = root[path: Array(pos.block.dropLast())],
              parent.isListItem, block.children.isEmpty, pos.block.last == 0 else { return splitBlock(&root, at: pos) }
        let itemPath = Array(pos.block.dropLast())
        let newItem = PMNode(type: parent.type, attrs: parent.type == "taskItem" ? ["checked": false] : nil,
                             content: [PMNode(type: "paragraph")])
        var next = itemPath
        next[next.count - 1] += 1
        root.insert([newItem], at: next)
        return TextPosition(block: next + [0], offset: 0)
    }

    // MARK: Lists

    /// The nearest list item around a textblock: (item path, path of the textblock inside it).
    static func enclosingItem(_ root: PMNode, _ block: [Int]) -> [Int]? {
        var path = Array(block.dropLast())
        while !path.isEmpty {
            if root[path: path]?.isListItem == true { return path }
            path.removeLast()
        }
        return nil
    }

    /// Tab (`sinkListItem`): the item moves into the previous item's nested list.
    public static func sinkListItem(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        guard let itemPath = enclosingItem(root, pos.block), let itemIndex = itemPath.last, itemIndex > 0 else { return nil }
        let listPath = Array(itemPath.dropLast())
        guard let list = root[path: listPath], let item = root[path: itemPath] else { return nil }
        let previousPath = listPath + [itemIndex - 1]
        guard let previous = root[path: previousPath] else { return nil }
        let inner = Array(pos.block.dropFirst(itemPath.count))
        var newItemPath: [Int]
        if let nested = previous.children.last, nested.type == list.type {
            let nestedPath = previousPath + [previous.children.count - 1]
            newItemPath = nestedPath + [nested.children.count]
            root.update(at: nestedPath) { $0.content = $0.children + [item] }
        } else {
            let attrs: [String: JSONValue]? = list.type == "orderedList" ? ["start": 1] : nil
            newItemPath = previousPath + [previous.children.count, 0]
            root.update(at: previousPath) { $0.content = $0.children + [PMNode(type: list.type, attrs: attrs, content: [item])] }
        }
        root.remove(at: itemPath)
        // Removing the item shifted nothing before it, so the new path is still valid.
        _ = newItemPath
        return TextPosition(block: newItemPath + inner, offset: pos.offset)
    }

    /// Shift-Tab (`liftListItem`): out of a nested list into the parent list (later siblings
    /// become its sub-list), or out of a top-level list into plain blocks.
    public static func liftListItem(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        guard let itemPath = enclosingItem(root, pos.block), let itemIndex = itemPath.last else { return nil }
        let listPath = Array(itemPath.dropLast())
        guard let list = root[path: listPath], var item = root[path: itemPath], let listIndex = listPath.last else { return nil }
        let inner = Array(pos.block.dropFirst(itemPath.count))
        let before = Array(list.children[..<itemIndex])
        let after = Array(list.children[(itemIndex + 1)...])
        let outerItemPath = Array(listPath.dropLast())

        if let outerItem = root[path: outerItemPath], outerItem.isListItem, let outerIndex = outerItemPath.last {
            // Nested: becomes the next item of the outer list.
            let outerListPath = Array(outerItemPath.dropLast())
            guard let outerList = root[path: outerListPath] else { return nil }
            if !after.isEmpty { item.content = item.children + [PMNode(type: list.type, attrs: list.attrs, content: after)] }
            item = converted(item, toItemOf: outerList.type)
            root.update(at: outerItemPath) { outer in
                var kids = outer.children
                if before.isEmpty { kids.remove(at: listIndex) } else { kids[listIndex].content = before }
                outer.content = kids
            }
            let newItemPath = outerListPath + [outerIndex + 1]
            root.insert([item], at: newItemPath)
            return TextPosition(block: newItemPath + inner, offset: pos.offset)
        }
        // Top level: split the list around the item's content.
        var replacement: [PMNode] = []
        if !before.isEmpty { replacement.append(PMNode(type: list.type, attrs: list.attrs, content: before)) }
        let liftedStart = listPath.count > 0 ? listIndex + replacement.count : 0
        replacement += item.children
        if !after.isEmpty { replacement.append(PMNode(type: list.type, attrs: list.attrs, content: after)) }
        root.replace(at: listPath, with: replacement)
        var newPath = Array(listPath.dropLast()) + [liftedStart]
        if let first = inner.first { newPath[newPath.count - 1] += first; newPath += inner.dropFirst() }
        return TextPosition(block: newPath, offset: pos.offset)
    }

    static func converted(_ item: PMNode, toItemOf listType: String) -> PMNode {
        let wanted = listType == "taskList" ? "taskItem" : "listItem"
        guard item.type != wanted else { return item }
        return PMNode(type: wanted, attrs: wanted == "taskItem" ? ["checked": false] : nil, content: item.children)
    }

    /// Bulleted / numbered / task list toolbar button: wraps the block, switches the list type, or
    /// (same type) lifts the item out.
    public static func toggleList(_ root: inout PMNode, _ listType: DocSchema.Node, at pos: TextPosition) -> TextPosition? {
        if let itemPath = enclosingItem(root, pos.block) {
            let listPath = Array(itemPath.dropLast())
            guard let list = root[path: listPath] else { return nil }
            if list.type == listType.rawValue { return liftListItem(&root, at: pos) }
            let attrs: [String: JSONValue]? = listType == .orderedList ? ["start": 1] : nil
            root.update(at: listPath) { node in
                node = PMNode(type: listType.rawValue, attrs: attrs, content: node.children.map { converted($0, toItemOf: listType.rawValue) })
            }
            return pos
        }
        guard let block = root[path: pos.block], block.isTextblock else { return nil }
        let paragraph = PMNode(type: "paragraph", content: block.type == "codeBlock" ? Inline.fromPlain(block.children) : block.children)
        let itemType = listType == .taskList ? "taskItem" : "listItem"
        let item = PMNode(type: itemType, attrs: itemType == "taskItem" ? ["checked": false] : nil, content: [paragraph])
        let attrs: [String: JSONValue]? = listType == .orderedList ? ["start": 1] : nil
        root.replace(at: pos.block, with: [PMNode(type: listType.rawValue, attrs: attrs, content: [item])])
        return TextPosition(block: pos.block + [0, 0], offset: min(pos.offset, Inline.size(paragraph.children)))
    }

    /// Ticks or unticks a task item (the checkbox).
    public static func toggleTask(_ root: inout PMNode, itemPath: [Int]) -> Bool {
        guard let item = root[path: itemPath], item.type == "taskItem" else { return false }
        let checked = item.attrs?["checked"]?.boolValue ?? false
        root.update(at: itemPath) { node in
            var attrs = node.attrs ?? [:]
            attrs["checked"] = .bool(!checked)
            node = PMNode(type: node.type, attrs: attrs, content: node.content)
        }
        return true
    }

    // MARK: Block types

    /// Paragraph / heading level / code block. Yjs can't rename an element, so the diff writer
    /// replaces it (as y-prosemirror does; S-1 finding 2).
    @discardableResult
    public static func setBlockType(_ root: inout PMNode, _ type: String, attrs: [String: JSONValue]?, at path: [Int]) -> Bool {
        guard let block = root[path: path], block.isTextblock else { return false }
        var content = block.children
        if type == "codeBlock", block.type != "codeBlock" { content = Inline.plain(content) }
        if type != "codeBlock", block.type == "codeBlock" { content = Inline.fromPlain(content) }
        let defaults = DocSchema.Node(rawValue: type)?.defaultAttrs ?? [:]
        root.replace(at: path, with: [PMNode(type: type, attrs: defaults.merging(attrs ?? [:]) { $1 }, content: content)])
        return true
    }

    /// Inserts a block (rule, embed, table) after the caret's block; an empty paragraph is
    /// replaced. The caret goes to the following textblock (created if there is none).
    public static func insertBlock(_ root: inout PMNode, _ node: PMNode, at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], let index = pos.block.last else { return nil }
        let parentPath = Array(pos.block.dropLast())
        var at = index + 1
        if block.type == "paragraph", block.children.isEmpty {
            root.replace(at: pos.block, with: [node])
            at = index
        } else {
            root.insert([node], at: parentPath + [at])
        }
        let nextPath = parentPath + [at + 1]
        if root[path: nextPath]?.isTextblock != true {
            root.insert([PMNode(type: "paragraph")], at: nextPath)
        }
        if node.type == "table", let first = node.firstTextblockPath() {
            return TextPosition(block: parentPath + [at] + first, offset: 0)
        }
        return TextPosition(block: nextPath, offset: 0)
    }

    // MARK: Marks

    /// ⌘B etc. over a range that may cross blocks: removes the mark if every character has it,
    /// else adds it (`code` removes the others; other marks skip `code` text).
    public static func toggleMark(_ root: inout PMNode, _ mark: PMMark, from a: TextPosition, to b: TextPosition) {
        var (a, b) = (a, b)
        if TextPosition.precedes(b, a) { swap(&a, &b) }
        let lines = root.linePaths().filter { root[path: $0]?.isTextblock == true && root[path: $0]?.type != "codeBlock" }
        guard let i = lines.firstIndex(where: { !$0.lexicographicallyPrecedes(a.block) }) else { return }
        var ranges: [([Int], Int, Int)] = []
        for path in lines[i...] {
            if b.block.lexicographicallyPrecedes(path) && path != b.block { break }
            let len = root[path: path]?.inlineLength ?? 0
            let from = path == a.block ? a.offset : 0
            let to = path == b.block ? b.offset : len
            if to > from { ranges.append((path, from, to)) }
        }
        let active = ranges.allSatisfy { path, from, to in
            Inline.slice(root[path: path]?.children ?? [], from: from, to: to).allSatisfy {
                !$0.isText || ($0.marks ?? []).contains { $0.type == mark.type }
            }
        }
        for (path, from, to) in ranges {
            root.update(at: path) { block in
                let (head, rest) = Inline.split(block.children, at: from)
                let (middle, tail) = Inline.split(rest, at: to - from)
                let changed = middle.map { node -> PMNode in
                    guard node.isText else { return node }
                    var marks = node.marks ?? []
                    if active {
                        marks.removeAll { $0.type == mark.type }
                    } else if mark.type == "code" {
                        marks = [mark]
                    } else if !marks.contains(where: { $0.type == "code" }) {
                        marks.removeAll { $0.type == mark.type }
                        marks.append(mark)
                    }
                    return .text(node.text ?? "", marks: marks)
                }
                block.content = PMNode(type: "x", content: head + changed + tail).normalized().children
            }
        }
    }
}
