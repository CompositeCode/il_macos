import Foundation

extension NSAttributedString.Key {
    /// `BlockAttribute` for every character of a textblock line (including its trailing "\n").
    public static let ilBlock = NSAttributedString.Key("il.block")
    /// `MarkAttribute` for marked text.
    public static let ilMarks = NSAttributedString.Key("il.marks")
    /// `NodeAttribute` for an inline leaf (`hardBreak` → U+2028, `image` → U+FFFC) or a block
    /// leaf (`horizontalRule`, `ilEmbed` → U+FFFC on its own line).
    public static let ilNode = NSAttributedString.Key("il.node")
}

/// One ancestor of a textblock (blockquote, list, list item, table cell, …).
public struct BlockAncestor: Hashable, Sendable {
    public var type: String
    public var attrs: [String: JSONValue]?
    /// Child-index path from the root. Identifies the container while rebuilding the tree.
    public var path: [Int]
}

/// Semantic description of a buffer line. The view layer styles from this (heading size,
/// list bullets, task checkboxes, table grid, code font); the model never stores fonts.
public final class BlockAttribute: NSObject, @unchecked Sendable {
    public let type: String
    public let attrs: [String: JSONValue]?
    public let path: [Int]
    public let ancestors: [BlockAncestor]

    init(type: String, attrs: [String: JSONValue]?, path: [Int], ancestors: [BlockAncestor]) {
        self.type = type; self.attrs = attrs; self.path = path; self.ancestors = ancestors
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? BlockAttribute else { return false }
        return type == other.type && attrs == other.attrs && path == other.path && ancestors == other.ancestors
    }
    public override var hash: Int { path.hashValue ^ type.hashValue }
}

public final class MarkAttribute: NSObject, @unchecked Sendable {
    public let marks: [PMMark]
    init(_ marks: [PMMark]) { self.marks = marks }
    public override func isEqual(_ object: Any?) -> Bool { (object as? MarkAttribute)?.marks == marks }
    public override var hash: Int { marks.hashValue }
}

public final class NodeAttribute: NSObject, @unchecked Sendable {
    public let node: PMNode
    init(_ node: PMNode) { self.node = node }
    public override func isEqual(_ object: Any?) -> Bool { (object as? NodeAttribute)?.node == node }
    public override var hash: Int { node.hashValue }
}

/// Where each block sits in the flattened buffer. Buffer offsets and `TextPosition` offsets
/// use the same units, so mapping is `block start + offset` in both directions.
public struct BlockLayout: Sendable {
    public struct Line: Sendable, Hashable {
        /// Path to the textblock (or block leaf).
        public var path: [Int]
        /// Buffer range of the line's content, excluding the trailing "\n".
        public var range: NSRange
        public var isTextblock: Bool
    }
    public private(set) var lines: [Line] = []

    public func position(forBufferOffset offset: Int) -> TextPosition? {
        guard let line = lineIndex(containing: offset).map({ lines[$0] }), line.isTextblock else { return nil }
        return TextPosition(block: line.path, offset: offset - line.range.location)
    }

    public func bufferOffset(for position: TextPosition) -> Int? {
        guard let line = lines.first(where: { $0.path == position.block }) else { return nil }
        return line.range.location + position.offset
    }

    /// Binary search: lines are sorted by location.
    public func lineIndex(containing offset: Int) -> Int? {
        var lo = 0, hi = lines.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let r = lines[mid].range
            if offset < r.location { hi = mid - 1 }
            else if offset > r.location + r.length { lo = mid + 1 } // the "\n" position belongs to the line
            else { return mid }
        }
        return nil
    }

    mutating func append(_ line: Line) { lines.append(line) }
}

/// Maps the y-prosemirror tree to a flat attributed buffer for TextKit 2 and back.
///
/// Each textblock is one paragraph ending in "\n". Block leaves are one U+FFFC paragraph.
/// `hardBreak` is U+2028; newlines inside a code block are U+2028 without an `ilNode`.
public enum BlockRenderer {
    public static let objectReplacement = "\u{FFFC}"
    public static let lineSeparator = "\u{2028}"

    public static func render(_ doc: PMNode) -> (NSAttributedString, BlockLayout) {
        let out = NSMutableAttributedString()
        var layout = BlockLayout()
        func walk(_ node: PMNode, path: [Int], ancestors: [BlockAncestor]) {
            guard let type = node.nodeType else { return }
            if type.isTextblock || type.isBlockLeaf {
                let block = BlockAttribute(type: node.type, attrs: node.attrs, path: path, ancestors: ancestors)
                let start = out.length
                if type.isBlockLeaf {
                    out.append(NSAttributedString(string: objectReplacement, attributes: [.ilBlock: block, .ilNode: NodeAttribute(node)]))
                } else {
                    for child in node.children {
                        var attrs: [NSAttributedString.Key: Any] = [.ilBlock: block]
                        if let marks = child.marks { attrs[.ilMarks] = MarkAttribute(marks) }
                        if child.isText {
                            var text = child.text ?? ""
                            if type == .codeBlock { text = text.replacingOccurrences(of: "\n", with: lineSeparator) }
                            out.append(NSAttributedString(string: text, attributes: attrs))
                        } else {
                            attrs[.ilNode] = NodeAttribute(child)
                            let glyph = child.type == DocSchema.Node.hardBreak.rawValue ? lineSeparator : objectReplacement
                            out.append(NSAttributedString(string: glyph, attributes: attrs))
                        }
                    }
                }
                layout.append(.init(path: path, range: NSRange(location: start, length: out.length - start), isTextblock: type.isTextblock))
                out.append(NSAttributedString(string: "\n", attributes: [.ilBlock: block]))
                return
            }
            let me = path.isEmpty ? ancestors : ancestors + [BlockAncestor(type: node.type, attrs: node.attrs, path: path)]
            for (i, child) in node.children.enumerated() { walk(child, path: path + [i], ancestors: me) }
        }
        walk(doc, path: [], ancestors: [])
        return (out, layout)
    }

    /// Rebuilds the tree from a buffer whose lines carry `ilBlock`. Lines that share an
    /// ancestor path share that container, so the tree comes back exactly. (Containers with no
    /// textblock inside, e.g. an empty `tableRow`, have no line and are not reproduced.)
    public static func parse(_ buffer: NSAttributedString) -> PMNode {
        final class Box { var node: PMNode; let path: [Int]; init(_ n: PMNode, _ p: [Int]) { node = n; path = p } }
        let root = Box(PMNode(type: "doc"), [])
        var stack: [Box] = [root]
        let ns = buffer.string as NSString
        var lineStart = 0
        while lineStart < ns.length {
            // Split on "\n" only: NSString.lineRange would also split on U+2028.
            let newline = ns.range(of: "\n", range: NSRange(location: lineStart, length: ns.length - lineStart))
            let contentEnd = newline.location == NSNotFound ? ns.length : newline.location
            let lineRange = NSRange(location: lineStart, length: min(contentEnd + 1, ns.length) - lineStart)
            let contentRange = NSRange(location: lineStart, length: contentEnd - lineStart)
            defer { lineStart = NSMaxRange(lineRange) }
            guard let block = buffer.attribute(.ilBlock, at: lineRange.location, effectiveRange: nil) as? BlockAttribute else { continue }

            // Pop containers that this line isn't inside, push the ones it opens.
            var depth = 0
            while depth < block.ancestors.count, depth + 1 < stack.count, stack[depth + 1].path == block.ancestors[depth].path { depth += 1 }
            while stack.count > depth + 1 { close(&stack) }
            for ancestor in block.ancestors[depth...] {
                stack.append(Box(PMNode(type: ancestor.type, attrs: ancestor.attrs), ancestor.path))
            }

            var content: [PMNode] = []
            buffer.enumerateAttributes(in: contentRange) { attrs, range, _ in
                if let node = (attrs[.ilNode] as? NodeAttribute)?.node {
                    if node.nodeType?.isBlockLeaf == true { content.append(node); return }
                    for _ in 0..<range.length { content.append(node) }
                    return
                }
                var text = ns.substring(with: range)
                if block.type == DocSchema.Node.codeBlock.rawValue { text = text.replacingOccurrences(of: lineSeparator, with: "\n") }
                content.append(.text(text, marks: (attrs[.ilMarks] as? MarkAttribute)?.marks ?? []))
            }
            if let leaf = content.first, leaf.nodeType?.isBlockLeaf == true {
                stack[stack.count - 1].node.content = stack[stack.count - 1].node.children + [leaf]
            } else {
                let textblock = PMNode(type: block.type, attrs: block.attrs, content: content).normalized()
                stack[stack.count - 1].node.content = stack[stack.count - 1].node.children + [textblock]
            }
        }
        while stack.count > 1 { close(&stack) }
        return root.node.normalized()

        func close(_ stack: inout [Box]) {
            let done = stack.removeLast()
            let parent = stack[stack.count - 1]
            parent.node.content = parent.node.children + [PMNode(type: done.node.type, attrs: done.node.attrs, content: done.node.children)]
        }
    }
}
