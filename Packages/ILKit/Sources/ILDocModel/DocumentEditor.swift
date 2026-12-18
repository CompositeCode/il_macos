import CYrs
import Foundation

/// A position inside a textblock: `block` is the child-index path from the root fragment to a
/// `paragraph`, `heading` or `codeBlock`; `offset` counts inline content the way ProseMirror
/// does (UTF-16 code units of text, 1 per `hardBreak` or `image`). The text buffer uses the same
/// units, so a buffer offset maps to `blockStart + offset` (see `BlockLayout`).
public struct TextPosition: Hashable, Sendable {
    public var block: [Int]
    public var offset: Int
    public init(block: [Int], offset: Int) { self.block = block; self.offset = offset }
}

/// The edits a native editor needs, each one Yjs transaction producing one v1 update
/// (`nil` when nothing changed). Split from the document so the TextKit bridge and tests
/// depend only on this role.
public protocol DocumentEditing {
    func insertText(_ text: String, at position: TextPosition, marks: [PMMark]) throws -> Data?
    func deleteText(in block: [Int], from offset: Int, length: Int) throws -> Data?
    func toggleMark(_ mark: PMMark, in block: [Int], from offset: Int, length: Int) throws -> Data?
    func setTextblockType(_ type: DocSchema.Node, attrs: [String: JSONValue], at block: [Int]) throws -> Data?
    func setAttribute(_ key: String, _ value: JSONValue, at path: [Int]) throws -> Data?
    func toggleTaskItem(at path: [Int]) throws -> Data?
    func insertBlocks(_ nodes: [PMNode], at path: [Int]) throws -> Data?
    func deleteBlock(at path: [Int]) throws -> Data?
    func splitBlock(at position: TextPosition) throws -> Data?
}

extension DocumentEditing {
    /// Inserts an `ilEmbed` block (`{url, label}`) at `path` (parent path + child index).
    public func insertEmbed(url: String, label: String?, at path: [Int]) throws -> Data? {
        var attrs: [String: JSONValue] = ["url": .string(url)]
        if let label { attrs["label"] = .string(label) }
        return try insertBlocks([PMNode(.ilEmbed, attrs: attrs)], at: path)
    }

    public func setHeading(level: Int?, at block: [Int]) throws -> Data? {
        if let level {
            return try setTextblockType(.heading, attrs: ["level": .number(Double(level))], at: block)
        }
        return try setTextblockType(.paragraph, attrs: [:], at: block)
    }
}

/// Inline children of a textblock with their offsets (in ProseMirror inline units).
private struct InlineChild {
    var node: YNode
    var start: Int
    var length: Int
    var childIndex: Int
}

extension YrsDocument: DocumentEditing {

    private func textblock(at path: [Int], _ txn: ReadTransaction) throws -> UnsafeMutablePointer<Branch> {
        let element = try element(at: path, txn)
        guard let type = DocSchema.Node(rawValue: Self.tag(of: element)), type.isTextblock else {
            throw YrsError.invalidPosition("\(path) is not a textblock")
        }
        return element
    }

    private func inlineChildren(of block: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) throws -> [InlineChild] {
        var offset = 0
        return try Self.children(of: block, txn).enumerated().map { index, node in
            let length: Int
            switch node {
            case .text(let t): length = Self.textLength(t, txn)
            case .element: length = 1
            }
            defer { offset += length }
            return InlineChild(node: node, start: offset, length: length, childIndex: index)
        }
    }

    public func insertText(_ text: String, at position: TextPosition, marks: [PMMark] = []) throws -> Data? {
        guard !text.isEmpty else { return nil }
        return try transact { txn in
            let block = try textblock(at: position.block, txn.read)
            let blockType = DocSchema.Node(rawValue: Self.tag(of: block))
            let effectiveMarks = blockType?.allowsMarks == false ? [] : marks
            let kids = try inlineChildren(of: block, txn.read)
            let total = kids.last.map { $0.start + $0.length } ?? 0
            guard position.offset >= 0, position.offset <= total else {
                throw YrsError.invalidPosition("offset \(position.offset) outside 0...\(total)")
            }
            // Prefer the text run that contains (or ends at) the offset.
            if let run = kids.first(where: {
                if case .text = $0.node { return position.offset >= $0.start && position.offset <= $0.start + $0.length }
                return false
            }) {
                Self.insertText(text, marks: effectiveMarks, into: run.node.branch, at: position.offset - run.start, txn)
                return
            }
            // Between inline leaves (or an empty block): create a new Y.XmlText there.
            let childIndex = kids.first(where: { $0.start >= position.offset })?.childIndex ?? kids.count
            let newText: UnsafeMutablePointer<Branch> = yxmlelem_insert_text(block, txn.raw, UInt32(childIndex))
            Self.insertText(text, marks: effectiveMarks, into: newText, at: 0, txn)
        }
    }

    public func deleteText(in blockPath: [Int], from offset: Int, length: Int) throws -> Data? {
        guard length > 0 else { return nil }
        return try transact { txn in
            let block = try textblock(at: blockPath, txn.read)
            let kids = try inlineChildren(of: block, txn.read)
            let total = kids.last.map { $0.start + $0.length } ?? 0
            guard offset >= 0, offset + length <= total else {
                throw YrsError.invalidPosition("range \(offset)+\(length) outside 0...\(total)")
            }
            let end = offset + length
            // Back to front so child indexes stay valid.
            for kid in kids.reversed() {
                let lo = max(offset, kid.start), hi = min(end, kid.start + kid.length)
                guard lo < hi else { continue }
                switch kid.node {
                case .text(let t):
                    yxmltext_remove_range(t, txn.raw, UInt32(lo - kid.start), UInt32(hi - lo))
                case .element:
                    yxmlelem_remove_range(block, txn.raw, UInt32(kid.childIndex), 1)
                }
            }
        }
    }

    public func toggleMark(_ mark: PMMark, in blockPath: [Int], from offset: Int, length: Int) throws -> Data? {
        guard length > 0, let markType = DocSchema.Mark(rawValue: mark.type) else { return nil }
        return try transact { txn in
            let block = try textblock(at: blockPath, txn.read)
            guard DocSchema.Node(rawValue: Self.tag(of: block))?.allowsMarks == true else {
                throw YrsError.invalidPosition("marks are not allowed in \(blockPath)")
            }
            let kids = try inlineChildren(of: block, txn.read)
            let end = offset + length
            var segments: [(UnsafeMutablePointer<Branch>, Int, Int, [YTextChunk], Int)] = []
            for kid in kids {
                guard case .text(let t) = kid.node else { continue }
                let lo = max(offset, kid.start), hi = min(end, kid.start + kid.length)
                guard lo < hi else { continue }
                segments.append((t, lo - kid.start, hi - lo, Self.chunks(of: t, txn.read), kid.start))
            }
            // Active if every character in the range already carries the mark.
            let allMarked = segments.allSatisfy { seg in
                var pos = 0
                for chunk in seg.3 {
                    let len = chunk.text.utf16.count
                    defer { pos += len }
                    let overlaps = pos < seg.1 + seg.2 && pos + len > seg.1
                    if overlaps, chunk.attributes[mark.type].map({ $0.isNull }) ?? true { return false }
                }
                return true
            }
            for (text, from, len, chunks, _) in segments {
                if allMarked {
                    Self.format(text, from: from, length: len, attributes: [mark.type: .null], txn)
                    continue
                }
                if markType.excludesOthers {
                    // Adding `code` removes every other mark, as ProseMirror does.
                    var attrs: [String: JSONValue] = [:]
                    for other in DocSchema.Mark.allCases { attrs[other.rawValue] = .null }
                    attrs[mark.type] = mark.yValue
                    Self.format(text, from: from, length: len, attributes: attrs, txn)
                } else {
                    // ProseMirror won't add a mark to text that has `code`: skip those chunks.
                    var pos = 0
                    for chunk in chunks {
                        let clen = chunk.text.utf16.count
                        defer { pos += clen }
                        let lo = max(from, pos), hi = min(from + len, pos + clen)
                        guard lo < hi else { continue }
                        if let code = chunk.attributes[DocSchema.Mark.code.rawValue], !code.isNull { continue }
                        Self.format(text, from: lo, length: hi - lo, attributes: [mark.type: mark.yValue], txn)
                    }
                }
            }
        }
    }

    /// Changes a textblock's attrs, or its type. Yjs can't rename an element, so a type change
    /// replaces the element (y-prosemirror does the same): concurrent edits by others inside the
    /// old element are lost, identically on every client.
    public func setTextblockType(_ type: DocSchema.Node, attrs: [String: JSONValue], at blockPath: [Int]) throws -> Data? {
        guard type.isTextblock else { throw YrsError.invalidPosition("\(type) is not a textblock type") }
        return try transact { txn in
            let block = try textblock(at: blockPath, txn.read)
            let current = Self.tag(of: block)
            let fullAttrs = type.defaultAttrs.merging(attrs) { _, new in new }
            if current == type.rawValue {
                let existing = Self.attributes(of: block, txn.read)
                for (key, value) in fullAttrs where existing[key] != value {
                    Self.setAttribute(key, value, on: block, txn)
                }
                return
            }
            var content = try Self.pmNodes(for: .element(block), txn.read).first?.children ?? []
            if type == .codeBlock {
                // codeBlock holds `text*` without marks.
                content = [PMNode.text(content.map { $0.type == "hardBreak" ? "\n" : $0.textContent }.joined())]
            }
            let (parent, index) = try parentAndIndex(of: blockPath, txn.read)
            yxmlelem_remove_range(parent, txn.raw, UInt32(index), 1)
            Self.insert([PMNode(type: type.rawValue, attrs: fullAttrs, content: content).normalized()],
                        into: parent, at: index, txn)
        }
    }

    public func setAttribute(_ key: String, _ value: JSONValue, at path: [Int]) throws -> Data? {
        try transact { txn in
            let element = try element(at: path, txn.read)
            if Self.attributes(of: element, txn.read)[key] == value { return }
            Self.setAttribute(key, value, on: element, txn)
        }
    }

    public func toggleTaskItem(at path: [Int]) throws -> Data? {
        try transact { txn in
            let element = try element(at: path, txn.read)
            guard Self.tag(of: element) == DocSchema.Node.taskItem.rawValue else {
                throw YrsError.invalidPosition("\(path) is not a taskItem")
            }
            let checked = Self.attributes(of: element, txn.read)["checked"]?.boolValue ?? false
            Self.setAttribute("checked", .bool(!checked), on: element, txn)
        }
    }

    public func insertBlocks(_ nodes: [PMNode], at path: [Int]) throws -> Data? {
        try transact { txn in
            let (parent, index) = try parentAndIndex(of: path, txn.read)
            guard index >= 0, index <= Int(yxmlelem_child_len(parent, txn.raw)) else {
                throw YrsError.invalidPosition("child index \(index) out of range")
            }
            Self.insert(nodes, into: parent, at: index, txn)
        }
    }

    public func deleteBlock(at path: [Int]) throws -> Data? {
        try transact { txn in
            let (parent, index) = try parentAndIndex(of: path, txn.read)
            guard index >= 0, index < Int(yxmlelem_child_len(parent, txn.raw)) else {
                throw YrsError.invalidPosition("child index \(index) out of range")
            }
            yxmlelem_remove_range(parent, txn.raw, UInt32(index), 1)
        }
    }

    /// Return key in a paragraph/heading: the content after the caret moves into a new block
    /// of the same type (heading → paragraph when splitting at the end, like Tiptap).
    /// Splitting list items / task items (`splitListItem`) is Phase 3 work.
    public func splitBlock(at position: TextPosition) throws -> Data? {
        try transact { txn in
            let block = try textblock(at: position.block, txn.read)
            guard let node = try Self.pmNodes(for: .element(block), txn.read).first else { return }
            let (head, tail) = Self.splitInline(node.children, at: position.offset)
            let total = node.children.reduce(0) { $0 + $1.inlineSize }
            guard position.offset >= 0, position.offset <= total else {
                throw YrsError.invalidPosition("offset \(position.offset) outside 0...\(total)")
            }
            _ = head
            // Remove the tail from the original block.
            let kids = try inlineChildren(of: block, txn.read)
            for kid in kids.reversed() where kid.start + kid.length > position.offset {
                let lo = max(position.offset, kid.start)
                switch kid.node {
                case .text(let t):
                    let from = lo - kid.start, len = kid.start + kid.length - lo
                    if len > 0 { yxmltext_remove_range(t, txn.raw, UInt32(from), UInt32(len)) }
                case .element:
                    yxmlelem_remove_range(block, txn.raw, UInt32(kid.childIndex), 1)
                }
            }
            let atEnd = position.offset == total
            let newType = (node.type == DocSchema.Node.heading.rawValue && atEnd) ? DocSchema.Node.paragraph.rawValue : node.type
            let newAttrs = newType == node.type ? node.attrs : nil
            let (parent, index) = try parentAndIndex(of: position.block, txn.read)
            Self.insert([PMNode(type: newType, attrs: newAttrs, content: tail)], into: parent, at: index + 1, txn)
        }
    }

    static func splitInline(_ nodes: [PMNode], at offset: Int) -> ([PMNode], [PMNode]) {
        var head: [PMNode] = [], tail: [PMNode] = []
        var pos = 0
        for node in nodes {
            let size = node.inlineSize
            if pos + size <= offset { head.append(node) }
            else if pos >= offset { tail.append(node) }
            else {
                let utf16 = Array((node.text ?? "").utf16)
                let cut = offset - pos
                head.append(PMNode.text(String(decoding: utf16[..<cut], as: UTF16.self), marks: node.marks ?? []))
                tail.append(PMNode.text(String(decoding: utf16[cut...], as: UTF16.self), marks: node.marks ?? []))
            }
            pos += size
        }
        return (head, tail)
    }
}
