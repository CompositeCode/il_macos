import CYrs
import Foundation

/// A child of a Yjs XML node: an element (`Y.XmlElement`) or a text run (`Y.XmlText`).
enum YNode {
    case element(UnsafeMutablePointer<Branch>)
    case text(UnsafeMutablePointer<Branch>)

    var branch: UnsafeMutablePointer<Branch> {
        switch self { case .element(let b), .text(let b): return b }
    }
}

/// A formatted run of a `Y.XmlText` (one Yjs delta insert).
struct YTextChunk {
    var text: String
    var attributes: [String: JSONValue]
}

// MARK: - Reading

extension YrsDocument {
    /// The y-prosemirror tree as ProseMirror JSON (`yXmlFragmentToProsemirrorJSON`).
    public func prosemirrorJSON() throws -> PMNode {
        try read { txn in
            PMNode(type: "doc", content: try Self.children(of: fragment, txn).flatMap { try Self.pmNodes(for: $0, txn) })
                .normalized()
        }
    }

    /// Direct children, walking siblings (O(n)); `yxmlelem_get(i)` is O(i) per call.
    static func children(of branch: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) throws -> [YNode] {
        var result: [YNode] = []
        var out = yxmlelem_first_child(branch)
        while let current = out {
            defer { youtput_destroy(current) }
            let node = try node(from: current)
            result.append(node)
            out = yxml_next_sibling(node.branch, txn.raw)
        }
        return result
    }

    /// One child by index without materialising its siblings.
    static func child(of branch: UnsafeMutablePointer<Branch>, at index: Int, _ txn: ReadTransaction) throws -> YNode? {
        guard index >= 0, index < Int(yxmlelem_child_len(branch, txn.raw)),
              let out = yxmlelem_get(branch, txn.raw, UInt32(index)) else { return nil }
        let mutableOut = UnsafeMutablePointer(mutating: out)
        defer { youtput_destroy(mutableOut) }
        return try node(from: out)
    }

    private static func node(from out: UnsafePointer<YOutput>) throws -> YNode {
        switch Int32(out.pointee.tag) {
        case Y_XML_ELEM: return .element(youtput_read_yxmlelem(out))
        case Y_XML_TEXT: return .text(youtput_read_yxmltext(out))
        default: throw YrsError.invalidPosition("unexpected child type \(out.pointee.tag) in XML node")
        }
    }

    static func tag(of element: UnsafeMutablePointer<Branch>) -> String {
        guard let cstr = yxmlelem_tag(element) else { return "" }
        defer { ystring_destroy(cstr) }
        return String(cString: cstr)
    }

    static func attributes(of element: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) -> [String: JSONValue] {
        guard let iter = yxmlelem_attr_iter(element, txn.raw) else { return [:] }
        defer { yxmlattr_iter_destroy(iter) }
        var attrs: [String: JSONValue] = [:]
        while let attr = yxmlattr_iter_next(iter) {
            defer { yxmlattr_destroy(attr) }
            guard let name = attr.pointee.name, let value = attr.pointee.value else { continue }
            attrs[String(cString: name)] = jsonValue(value)
        }
        return attrs
    }

    static func textLength(_ text: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) -> Int {
        Int(yxmltext_len(text, txn.raw))
    }

    static func chunks(of text: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) -> [YTextChunk] {
        var count: UInt32 = 0
        guard let chunks = ytext_chunks(text, txn.raw, &count) else { return [] }
        defer { ychunks_destroy(chunks, count) }
        var result: [YTextChunk] = []
        for i in 0..<Int(count) {
            let chunk = chunks[i]
            guard Int32(chunk.data.tag) == Y_JSON_STR, let str = chunk.data.value.str else { continue }
            var attributes: [String: JSONValue] = [:]
            for j in 0..<Int(chunk.fmt_len) {
                let entry = chunk.fmt[j]
                guard let key = entry.key, let value = entry.value else { continue }
                attributes[String(cString: key)] = jsonValue(value)
            }
            result.append(YTextChunk(text: String(cString: str), attributes: attributes))
        }
        return result
    }

    static func pmNodes(for node: YNode, _ txn: ReadTransaction) throws -> [PMNode] {
        switch node {
        case .text(let text):
            return chunks(of: text, txn).map { chunk in
                PMNode.text(chunk.text, marks: marks(fromYAttributes: chunk.attributes))
            }
        case .element(let element):
            let content = try children(of: element, txn).flatMap { try pmNodes(for: $0, txn) }
            return [PMNode(type: tag(of: element), attrs: attributes(of: element, txn), content: content)]
        }
    }

    static func marks(fromYAttributes attributes: [String: JSONValue]) -> [PMMark] {
        attributes.compactMap { key, value in
            if value.isNull { return nil } // a removed format (Yjs `{bold: null}`)
            if case .object(let attrs) = value {
                return PMMark(type: DocSchema.markName(fromYAttribute: key), attrs: attrs)
            }
            return PMMark(type: DocSchema.markName(fromYAttribute: key))
        }
    }

    static func jsonValue(_ out: UnsafePointer<YOutput>) -> JSONValue {
        let o = out.pointee
        switch Int32(o.tag) {
        case Y_JSON_BOOL: return .bool(o.value.flag != 0)
        case Y_JSON_NUM: return .number(o.value.num)
        case Y_JSON_INT: return .number(Double(o.value.integer))
        case Y_JSON_STR: return o.value.str.map { .string(String(cString: $0)) } ?? .null
        case Y_JSON_ARR:
            guard let items = o.value.array else { return .array([]) }
            return .array((0..<Int(o.len)).map { jsonValue(items + $0) })
        case Y_JSON_MAP:
            guard let entries = o.value.map else { return .object([:]) }
            var dict: [String: JSONValue] = [:]
            for i in 0..<Int(o.len) {
                guard let key = entries[i].key, let value = entries[i].value else { continue }
                dict[String(cString: key)] = jsonValue(value)
            }
            return .object(dict)
        default: return .null
        }
    }

    /// The element at a child-index path from the root fragment.
    func element(at path: [Int], _ txn: ReadTransaction) throws -> UnsafeMutablePointer<Branch> {
        var branch = fragment
        for index in path {
            guard case .element(let child)? = try Self.child(of: branch, at: index, txn) else {
                throw YrsError.invalidPosition("no element at path \(path)")
            }
            branch = child
        }
        return branch
    }

    func parentAndIndex(of path: [Int], _ txn: ReadTransaction) throws -> (UnsafeMutablePointer<Branch>, Int) {
        guard let last = path.last else { throw YrsError.invalidPosition("empty path") }
        return (try element(at: Array(path.dropLast()), txn), last)
    }
}

// MARK: - Writing

extension YrsDocument {
    /// Inserts ProseMirror nodes as children of `parent` at child index `index`, the way
    /// y-prosemirror's `createTypeFromElementNode` does: elements with their non-null attrs,
    /// consecutive text nodes merged into one `Y.XmlText` with marks as formatting attributes.
    static func insert(_ nodes: [PMNode], into parent: UnsafeMutablePointer<Branch>, at index: Int,
                       _ txn: WriteTransaction) {
        var position = index
        var i = 0
        while i < nodes.count {
            if nodes[i].isText {
                var run: [PMNode] = []
                while i < nodes.count, nodes[i].isText { run.append(nodes[i]); i += 1 }
                let text: UnsafeMutablePointer<Branch> = yxmlelem_insert_text(parent, txn.raw, UInt32(position))
                var offset = 0
                for node in run {
                    insertText(node.text ?? "", marks: node.marks ?? [], into: text, at: offset, txn)
                    offset += (node.text ?? "").utf16.count
                }
            } else {
                let node = nodes[i]
                let element: UnsafeMutablePointer<Branch> = node.type.withCString {
                    yxmlelem_insert_elem(parent, txn.raw, UInt32(position), $0)
                }
                for (key, value) in (node.attrs ?? [:]).sorted(by: { $0.key < $1.key }) where !value.isNull {
                    setAttribute(key, value, on: element, txn)
                }
                insert(node.children, into: element, at: 0, txn)
                i += 1
            }
            position += 1
        }
    }

    static func setAttribute(_ key: String, _ value: JSONValue, on element: UnsafeMutablePointer<Branch>,
                             _ txn: WriteTransaction) {
        if value.isNull {
            key.withCString { yxmlelem_remove_attr(element, txn.raw, $0) }
            return
        }
        key.withCString { k in
            value.jsonString.withCString { json in
                var input = yinput_json(UnsafeMutablePointer(mutating: json))
                yxmlelem_insert_attr(element, txn.raw, k, &input)
            }
        }
    }

    /// Inserts text with exactly `marks`: marks of the schema not listed are explicitly negated,
    /// as Yjs `insert()` does, so typing after a bold run with no marks isn't bold.
    static func insertText(_ string: String, marks: [PMMark], into text: UnsafeMutablePointer<Branch>,
                           at offset: Int, _ txn: WriteTransaction) {
        guard !string.isEmpty else { return }
        var attrs: [String: JSONValue] = [:]
        for mark in DocSchema.Mark.allCases { attrs[mark.rawValue] = .null }
        for mark in marks { attrs[mark.type] = mark.yValue }
        string.withCString { str in
            JSONValue.object(attrs).jsonString.withCString { json in
                var input = yinput_json(UnsafeMutablePointer(mutating: json))
                yxmltext_insert(text, txn.raw, UInt32(offset), str, &input)
            }
        }
    }

    static func format(_ text: UnsafeMutablePointer<Branch>, from: Int, length: Int,
                       attributes: [String: JSONValue], _ txn: WriteTransaction) {
        guard length > 0 else { return }
        JSONValue.object(attributes).jsonString.withCString { json in
            var input = yinput_json(UnsafeMutablePointer(mutating: json))
            yxmltext_format(text, txn.raw, UInt32(from), UInt32(length), &input)
        }
    }

    /// Replaces the whole document (used to build fixtures and brand-new documents).
    public func replaceContent(with doc: PMNode) throws -> Data? {
        try transact { txn in
            let count = yxmlelem_child_len(fragment, txn.raw)
            if count > 0 { yxmlelem_remove_range(fragment, txn.raw, 0, count) }
            Self.insert(doc.children, into: fragment, at: 0, txn)
        }
    }
}
