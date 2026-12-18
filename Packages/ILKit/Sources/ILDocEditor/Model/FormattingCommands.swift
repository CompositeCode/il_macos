import Foundation
import ILDocModel

// Toolbar and Format menu commands that the gate didn't need: quotes, links, block moves and
// inline images. Pure transforms of the scope's tree, like the rest of `EditorCommands`.
extension EditorCommands {

    // MARK: Quotes

    /// The nearest blockquote around a textblock, if any.
    static func enclosingQuote(_ root: PMNode, _ block: [Int]) -> [Int]? {
        var path = Array(block.dropLast())
        while !path.isEmpty {
            if root[path: path]?.type == "blockquote" { return path }
            path.removeLast()
        }
        return nil
    }

    /// Quote button (Tiptap `toggleBlockquote`): inside a quote, unwraps it; otherwise wraps the
    /// block (or, inside a list, the list around it, since an item must start with a paragraph).
    public static func toggleBlockquote(_ root: inout PMNode, at pos: TextPosition) -> TextPosition? {
        if let quotePath = enclosingQuote(root, pos.block), let quote = root[path: quotePath] {
            root.replace(at: quotePath, with: quote.children)
            let inner = Array(pos.block.dropFirst(quotePath.count))
            guard let first = inner.first else { return nil }
            var path = quotePath
            path[path.count - 1] += first
            return TextPosition(block: path + inner.dropFirst(), offset: pos.offset)
        }
        var wrapPath = pos.block
        if let item = enclosingItem(root, pos.block) { wrapPath = Array(item.dropLast()) }
        guard !wrapPath.isEmpty, let node = root[path: wrapPath] else { return nil }
        root.replace(at: wrapPath, with: [PMNode(type: "blockquote", content: [node])])
        let inner = Array(pos.block.dropFirst(wrapPath.count))
        return TextPosition(block: wrapPath + [0] + inner, offset: pos.offset)
    }

    // MARK: Marks with attributes (links)

    /// Sets (or with `mark == nil` removes) every mark of `type` from `a` to `b`. Text with the
    /// `code` mark keeps its marks when adding another (code excludes the others).
    public static func setMark(_ root: inout PMNode, type: String, _ mark: PMMark?, from a: TextPosition, to b: TextPosition) {
        var (a, b) = (a, b)
        if TextPosition.precedes(b, a) { swap(&a, &b) }
        let lines = root.linePaths().filter { root[path: $0]?.isTextblock == true && root[path: $0]?.type != "codeBlock" }
        guard let i = lines.firstIndex(where: { !$0.lexicographicallyPrecedes(a.block) }) else { return }
        for path in lines[i...] {
            if b.block.lexicographicallyPrecedes(path) && path != b.block { break }
            let len = root[path: path]?.inlineLength ?? 0
            let from = path == a.block ? a.offset : 0
            let to = path == b.block ? b.offset : len
            guard to > from else { continue }
            root.update(at: path) { block in
                let (head, rest) = Inline.split(block.children, at: from)
                let (middle, tail) = Inline.split(rest, at: to - from)
                let changed = middle.map { node -> PMNode in
                    guard node.isText else { return node }
                    var marks = (node.marks ?? []).filter { $0.type != type }
                    if let mark, !marks.contains(where: { $0.type == "code" }) || mark.type == "code" { marks.append(mark) }
                    return .text(node.text ?? "", marks: marks)
                }
                block.content = PMNode(type: "x", content: head + changed + tail).normalized().children
            }
        }
    }

    /// A link mark as the website's editor stores it (Tiptap Link defaults, nulls included).
    public static func linkMark(href: String) -> PMMark {
        var attrs = DocSchema.Mark.link.defaultAttrs
        attrs["href"] = .string(href)
        return PMMark(type: "link", attrs: attrs)
    }

    // MARK: Moving blocks

    /// Moves the sibling at `from` to sit before the sibling now at `to` (0...count) inside the
    /// container at `parent`. Returns the moved node's new index, or nil if nothing moved.
    @discardableResult
    public static func moveChild(_ root: inout PMNode, parent: [Int], from: Int, to: Int) -> Int? {
        guard let container = root[path: parent], container.children.indices.contains(from),
              (0...container.children.count).contains(to), to != from, to != from + 1 else { return nil }
        var kids = container.children
        let node = kids.remove(at: from)
        let target = to > from ? to - 1 : to
        kids.insert(node, at: target)
        root.update(at: parent) { $0.content = kids }
        return target
    }

    /// The block a "move up / down" acts on: the list item around the caret, else the top-level
    /// block (inside a cell: the cell's child).
    static func movableBlock(_ root: PMNode, _ block: [Int]) -> [Int] {
        if let item = enclosingItem(root, block) { return item }
        return [block[0]]
    }
}

extension Inline {
    /// The extent of the run of `type` marks (equal attributes) around `offset`, for editing a
    /// link with the caret inside it.
    static func markRange(_ nodes: [PMNode], at offset: Int, type: String) -> (range: Range<Int>, mark: PMMark)? {
        var pos = 0
        var spans: [(Range<Int>, PMMark?)] = []
        for node in nodes {
            let size = node.isText ? (node.text ?? "").utf16.count : 1
            spans.append((pos..<(pos + size), node.isText ? node.marks?.first { $0.type == type } : nil))
            pos += size
        }
        // The character after the caret, else the one before.
        guard let hit = spans.firstIndex(where: { $0.0.contains(offset) && $0.1 != nil })
                ?? spans.firstIndex(where: { $0.0.upperBound == offset && $0.1 != nil }),
              let mark = spans[hit].1 else { return nil }
        var lo = hit, hi = hit
        while lo > 0, spans[lo - 1].1 == mark { lo -= 1 }
        while hi + 1 < spans.count, spans[hi + 1].1 == mark { hi += 1 }
        return (spans[lo].0.lowerBound..<spans[hi].0.upperBound, mark)
    }
}
