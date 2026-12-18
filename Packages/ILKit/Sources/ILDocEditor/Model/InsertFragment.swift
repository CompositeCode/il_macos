import Foundation
import ILDocModel

extension EditorCommands {
    /// Rich paste (ProseMirror `replaceSelection` with a slice, simplified): inserts `blocks` at the
    /// caret. One paragraph becomes inline content. Otherwise the textblock is split: its head takes
    /// the first pasted paragraph's content, the last pasted paragraph takes its tail, and the
    /// blocks in between go in as siblings. Lists pasted into a list item become sibling items.
    /// The caret ends after the pasted content.
    public static func insertFragment(_ root: inout PMNode, _ fragment: [PMNode], at pos: TextPosition) -> TextPosition? {
        var blocks = fragment
        guard !blocks.isEmpty, let block = root[path: pos.block], block.isTextblock, let index = pos.block.last else { return nil }
        if blocks.count == 1, blocks[0].type == "paragraph" {
            return insertInline(&root, blocks[0].children, at: pos)
        }
        if block.type == "codeBlock" {
            let text = blocks.map(\.textContent).joined(separator: "\n")
            return insertInline(&root, text.isEmpty ? [] : [.text(text)], at: pos)
        }
        let parentPath = Array(pos.block.dropLast())
        guard let parent = root[path: parentPath] else { return nil }

        if parent.isListItem, index == 0, blocks.allSatisfy(\.isList), let itemIndex = parentPath.last,
           let list = root[path: Array(parentPath.dropLast())] {
            return pasteItems(&root, blocks.flatMap(\.children).map { converted($0, toItemOf: list.type) },
                              itemPath: parentPath, itemIndex: itemIndex, at: pos)
        }

        let (head, tail) = Inline.split(block.children, at: pos.offset)
        var out: [PMNode] = []
        var headBlock = PMNode(type: block.type, attrs: block.attrs, content: head)
        var mergedFirst = false
        if blocks.first?.type == "paragraph" {
            headBlock.content = PMNode(type: "x", content: head + blocks.removeFirst().children).normalized().content
            mergedFirst = true
        }
        if !head.isEmpty || mergedFirst || block.type != "paragraph" || blocks.isEmpty { out.append(headBlock) }

        var caretIndex: Int
        var caretRel: [Int]
        var caretOffset: Int
        if let last = blocks.last, last.type == "paragraph" {
            caretOffset = last.inlineLength
            blocks[blocks.count - 1].content = PMNode(type: "x", content: last.children + tail).normalized().content
            out += blocks
            caretIndex = out.count - 1
            caretRel = []
        } else if !blocks.isEmpty {
            out += blocks
            caretIndex = out.count - 1
            let lastBlock = out[caretIndex]
            if let rel = lastBlock.isTextblock ? [] : lastBlock.lastTextblockPath() {
                caretRel = rel
                caretOffset = lastBlock[path: rel]?.inlineLength ?? 0
            } else {
                // A rule, embed or table last: the caret goes into the tail paragraph.
                out.append(PMNode(type: "paragraph", content: tail))
                caretIndex = out.count - 1
                caretRel = []
                caretOffset = 0
                root.replace(at: pos.block, with: out)
                Normalizer.normalize(&root)
                return TextPosition(block: parentPath + [index + caretIndex], offset: caretOffset)
            }
            if !tail.isEmpty { out.append(PMNode(type: block.type == "heading" ? "paragraph" : block.type, content: tail)) }
        } else {
            // Only the first paragraph was pasted (merged into the head); the tail stays a block.
            caretIndex = out.count - 1
            caretRel = []
            caretOffset = headBlock.inlineLength
            if !tail.isEmpty { out.append(PMNode(type: block.type, attrs: block.attrs, content: tail)) }
        }
        root.replace(at: pos.block, with: out)
        Normalizer.normalize(&root)
        return TextPosition(block: parentPath + [index + caretIndex] + caretRel, offset: caretOffset)
    }

    /// Pasting list items into a list item: they become siblings after the caret's item, which is
    /// split at the caret (or replaced, if it's empty).
    private static func pasteItems(_ root: inout PMNode, _ items: [PMNode], itemPath: [Int], itemIndex: Int,
                                   at pos: TextPosition) -> TextPosition? {
        guard let item = root[path: itemPath], let block = root[path: pos.block], !items.isEmpty else { return nil }
        let listPath = Array(itemPath.dropLast())
        let (head, tail) = Inline.split(block.children, at: pos.offset)
        var replacement: [PMNode] = []
        let itemIsEmpty = block.children.isEmpty && item.children.count == 1
        if !itemIsEmpty {
            var kept = item
            kept.content = [PMNode(type: block.type, attrs: block.attrs, content: head)]
            replacement.append(kept)
        }
        var pasted = items
        if !tail.isEmpty || item.children.count > 1 {
            // The caret's item's tail (and its sub-lists) follows the pasted items' last one.
            var last = pasted.removeLast()
            let lastPara = last.children.first ?? PMNode(type: "paragraph")
            last.content = [PMNode(type: "paragraph", content: lastPara.children + tail)] + last.children.dropFirst() + item.children.dropFirst()
            pasted.append(last)
        }
        replacement += pasted
        root.update(at: listPath) { list in
            var kids = list.children
            kids.replaceSubrange(itemIndex...itemIndex, with: replacement)
            list.content = kids
        }
        let lastIndex = itemIndex + replacement.count - 1
        let lastItem = replacement[replacement.count - 1]
        let offset = (items.last?.children.first?.inlineLength) ?? 0
        Normalizer.normalize(&root)
        _ = lastItem
        return TextPosition(block: listPath + [lastIndex, 0], offset: offset)
    }
}
