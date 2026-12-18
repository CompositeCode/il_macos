import Foundation
import ILDocModel

// Value-type helpers for editing ProseMirror trees. Commands are pure functions over `PMNode`;
// `EditorDocument` writes their result to Yjs with `replaceChildren` (a minimal diff).

extension PMNode {
    /// Replaces the node at `path` with `nodes` (zero or more). `path` must not be empty.
    mutating func replace(at path: [Int], with nodes: [PMNode]) {
        guard let index = path.last else { return }
        let parentPath = Array(path.dropLast())
        update(at: parentPath) { parent in
            var kids = parent.children
            kids.replaceSubrange(index...index, with: nodes)
            parent.content = kids.isEmpty ? nil : kids
        }
    }

    mutating func insert(_ nodes: [PMNode], at path: [Int]) {
        guard let index = path.last else { return }
        update(at: Array(path.dropLast())) { parent in
            var kids = parent.children
            kids.insert(contentsOf: nodes, at: min(index, kids.count))
            parent.content = kids.isEmpty ? nil : kids
        }
    }

    mutating func remove(at path: [Int]) { replace(at: path, with: []) }

    /// Mutates the node at `path` in place.
    mutating func update(at path: [Int], _ body: (inout PMNode) -> Void) {
        guard let first = path.first else { body(&self); return }
        guard var kids = content, first >= 0, first < kids.count else { return }
        kids[first].update(at: Array(path.dropFirst()), body)
        content = kids
    }

    var isTextblock: Bool { nodeType?.isTextblock == true }
    var isBlockLeaf: Bool { nodeType?.isBlockLeaf == true }
    var isList: Bool { type == "bulletList" || type == "orderedList" || type == "taskList" }
    var isListItem: Bool { type == "listItem" || type == "taskItem" }
    var isCell: Bool { type == "tableCell" || type == "tableHeader" }
    var inlineLength: Int { Inline.size(children) }

    /// Path (relative to this node) of the last textblock in document order, if any.
    func lastTextblockPath() -> [Int]? {
        for (i, child) in children.enumerated().reversed() {
            if child.isTextblock { return [i] }
            if let inner = child.lastTextblockPath() { return [i] + inner }
        }
        return nil
    }

    func firstTextblockPath() -> [Int]? {
        for (i, child) in children.enumerated() {
            if child.isTextblock { return [i] }
            if let inner = child.firstTextblockPath() { return [i] + inner }
        }
        return nil
    }

    /// Paths of every textblock and block leaf in document order (the editor's lines). Tables
    /// count as one unit when `tablesAsUnits` is set (the main editor shows them as one line).
    func linePaths(tablesAsUnits: Bool = false, prefix: [Int] = []) -> [[Int]] {
        var out: [[Int]] = []
        for (i, child) in children.enumerated() {
            let path = prefix + [i]
            if child.isTextblock || child.isBlockLeaf || (tablesAsUnits && child.type == "table") {
                out.append(path)
            } else {
                out += child.linePaths(tablesAsUnits: tablesAsUnits, prefix: path)
            }
        }
        return out
    }
}

/// Inline content (text nodes and inline leaves) measured in ProseMirror units.
enum Inline {
    static func size(_ nodes: [PMNode]) -> Int {
        nodes.reduce(0) { $0 + ($1.isText ? ($1.text ?? "").utf16.count : 1) }
    }

    static func split(_ nodes: [PMNode], at offset: Int) -> ([PMNode], [PMNode]) {
        var head: [PMNode] = [], tail: [PMNode] = []
        var pos = 0
        for node in nodes {
            let size = node.isText ? (node.text ?? "").utf16.count : 1
            if pos + size <= offset { head.append(node) }
            else if pos >= offset { tail.append(node) }
            else {
                let units = Array((node.text ?? "").utf16)
                let cut = offset - pos
                head.append(.text(String(decoding: units[..<cut], as: UTF16.self), marks: node.marks ?? []))
                tail.append(.text(String(decoding: units[cut...], as: UTF16.self), marks: node.marks ?? []))
            }
            pos += size
        }
        return (head, tail)
    }

    static func slice(_ nodes: [PMNode], from: Int, to: Int) -> [PMNode] {
        split(split(nodes, at: to).0, at: from).1
    }

    static func insert(_ inserted: [PMNode], into nodes: [PMNode], at offset: Int) -> [PMNode] {
        let (head, tail) = split(nodes, at: offset)
        return PMNode(type: "x", content: head + inserted + tail).normalized().children
    }

    static func delete(_ nodes: [PMNode], from: Int, to: Int) -> [PMNode] {
        let (head, rest) = split(nodes, at: from)
        let tail = split(rest, at: to - from).1
        return PMNode(type: "x", content: head + tail).normalized().children
    }

    /// Marks a character typed at `offset` gets (ProseMirror `$pos.marks()`): those of the
    /// character before, or after at the start of the block. Every mark in this schema is
    /// inclusive, so link and code continue while you type at their end.
    static func marks(at offset: Int, in nodes: [PMNode]) -> [PMMark] {
        var pos = 0
        var after: [PMMark]?
        for node in nodes {
            let size = node.isText ? (node.text ?? "").utf16.count : 1
            if offset > pos && offset <= pos + size { return node.isText ? (node.marks ?? []) : [] }
            if offset == pos, after == nil { after = node.isText ? (node.marks ?? []) : [] }
            pos += size
        }
        return offset == 0 ? (after ?? []) : []
    }

    /// Text content for a code block (hard breaks become newlines, marks are dropped).
    static func plain(_ nodes: [PMNode]) -> [PMNode] {
        let text = nodes.map { $0.isText ? ($0.text ?? "") : ($0.type == "hardBreak" ? "\n" : "") }.joined()
        return text.isEmpty ? [] : [.text(text)]
    }

    /// Code block text → paragraph content (newlines become hard breaks).
    static func fromPlain(_ nodes: [PMNode]) -> [PMNode] {
        var out: [PMNode] = []
        for node in nodes where node.isText {
            let parts = (node.text ?? "").components(separatedBy: "\n")
            for (i, part) in parts.enumerated() {
                if i > 0 { out.append(PMNode(.hardBreak)) }
                if !part.isEmpty { out.append(.text(part, marks: node.marks ?? [])) }
            }
        }
        return out
    }
}

extension TextPosition {
    /// Document order: by path (lexicographic), then offset.
    static func precedes(_ a: TextPosition, _ b: TextPosition) -> Bool {
        if a.block != b.block { return a.block.lexicographicallyPrecedes(b.block) }
        return a.offset < b.offset
    }
}
