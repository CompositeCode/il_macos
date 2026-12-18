import Foundation
import ILDocModel

/// A point in the editor's line list: `line` indexes the lines (textblocks, block leaves and, in
/// the main editor, whole tables) in document order; `offset` is inline units (0 or 1 on a leaf).
public struct LinePoint: Equatable, Comparable, Sendable {
    public var line: Int
    public var offset: Int
    public init(line: Int, offset: Int) { self.line = line; self.offset = offset }
    public static func < (a: LinePoint, b: LinePoint) -> Bool { (a.line, a.offset) < (b.line, b.offset) }
}

extension EditorCommands {

    /// Deletes everything between two line points (a selection that may cover leaves, tables and
    /// several textblocks) and returns the caret. The first textblock keeps its head and gets the
    /// last textblock's tail, as ProseMirror's `deleteSelection` does. `lines` are the paths of the
    /// editor's lines and `isTextblock` says which are textblocks.
    public static func deleteLines(_ root: inout PMNode, lines: [[Int]], isTextblock: [Bool],
                                   from: LinePoint, to: LinePoint) -> TextPosition? {
        let (from, to) = from <= to ? (from, to) : (to, from)
        guard lines.indices.contains(from.line), lines.indices.contains(to.line) else { return nil }
        if from == to {
            return isTextblock[from.line] ? TextPosition(block: lines[from.line], offset: from.offset) : nil
        }
        let i = from.line, j = to.line
        if i == j, isTextblock[i] {
            return deleteRange(&root, from: TextPosition(block: lines[i], offset: from.offset),
                               to: TextPosition(block: lines[i], offset: to.offset))
        }
        // Which whole units go.
        var removals: [[Int]] = []
        for k in i...j {
            if isTextblock[k] {
                if k != i && k != j { removals.append(lines[k]) }
            } else {
                let covered = (k > i || from.offset == 0) && (k < j || to.offset >= 1)
                if covered { removals.append(lines[k]) }
            }
        }
        var caret: TextPosition?
        if isTextblock[i] && isTextblock[j] {
            // Merge j's tail into i, drop j.
            let tail = Inline.split(root[path: lines[j]]?.children ?? [], at: to.offset).1
            root.update(at: lines[i]) { block in
                let head = Inline.split(block.children, at: from.offset).0
                let added = block.type == "codeBlock" ? Inline.plain(tail) : tail
                block.content = PMNode(type: "x", content: head + added).normalized().children
            }
            removals.append(lines[j])
            caret = TextPosition(block: lines[i], offset: from.offset)
        } else if isTextblock[i] {
            root.update(at: lines[i]) { $0.content = Inline.split($0.children, at: from.offset).0 }
            caret = TextPosition(block: lines[i], offset: from.offset)
        } else if isTextblock[j] {
            root.update(at: lines[j]) { $0.content = Inline.split($0.children, at: to.offset).1 }
            caret = TextPosition(block: lines[j], offset: 0)
        }
        // Remove from the end so earlier paths stay valid; adjust the caret for each removal.
        for path in removals.sorted(by: { $1.lexicographicallyPrecedes($0) }) {
            root.remove(at: path)
            if let c = caret { caret = adjusted(c, removing: path) }
        }
        if caret == nil {
            // Only leaves were selected: a fresh paragraph where they were.
            root.insert([PMNode(type: "paragraph")], at: lines[i])
            caret = TextPosition(block: lines[i], offset: 0)
        }
        Normalizer.normalize(&root, prune: true)
        if let c = caret, root[path: c.block]?.isTextblock != true {
            caret = root.firstTextblockPath().map { TextPosition(block: $0, offset: 0) }
        }
        return caret
    }

    static func adjusted(_ pos: TextPosition, removing removed: [Int]) -> TextPosition? {
        let path = pos.block
        if path.starts(with: removed) { return nil }
        let k = removed.count - 1
        guard k >= 0, path.count > k, Array(path.prefix(k)) == Array(removed.prefix(k)), path[k] > removed[k] else { return pos }
        var p = path
        p[k] -= 1
        return TextPosition(block: p, offset: pos.offset)
    }

    /// Typing or pasting where the caret is on a block leaf or table line: a new paragraph before
    /// (offset 0) or after (offset 1) the leaf.
    public static func paragraphBeside(_ root: inout PMNode, leaf path: [Int], after: Bool) -> TextPosition {
        var at = path
        if after { at[at.count - 1] += 1 }
        root.insert([PMNode(type: "paragraph")], at: at)
        return TextPosition(block: at, offset: 0)
    }
}
