import Foundation

/// A ProseMirror mark in the JSON shape `yXmlFragmentToProsemirrorJSON` produces.
public struct PMMark: Hashable, Sendable, Codable {
    public var type: String
    /// `nil` when the mark has no attributes (bold, italic, …), as on the website.
    public var attrs: [String: JSONValue]?

    public init(type: String, attrs: [String: JSONValue]? = nil) {
        self.type = type
        self.attrs = (attrs?.isEmpty ?? true) ? nil : attrs
    }

    public init(_ type: DocSchema.Mark, attrs: [String: JSONValue]? = nil) {
        self.init(type: type.rawValue, attrs: attrs)
    }

    /// The value stored as the Yjs text formatting attribute (`{"bold": {}}`).
    var yValue: JSONValue { .object(attrs ?? [:]) }
}

/// A ProseMirror node in the JSON shape of `yXmlFragmentToProsemirrorJSON`: the same tree the
/// website's editor holds. Empty `attrs`, `content` and `marks` are normalised to `nil` so two
/// trees compare equal exactly when the JSON the website would produce is equal.
public struct PMNode: Hashable, Sendable, Codable {
    public var type: String
    public var attrs: [String: JSONValue]?
    public var content: [PMNode]?
    public var text: String?
    public var marks: [PMMark]?

    public init(type: String, attrs: [String: JSONValue]? = nil, content: [PMNode]? = nil,
                text: String? = nil, marks: [PMMark]? = nil) {
        self.type = type
        let liveAttrs = attrs?.filter { !$0.value.isNull }
        self.attrs = (liveAttrs?.isEmpty ?? true) ? nil : liveAttrs
        self.content = (content?.isEmpty ?? true) ? nil : content
        self.text = text
        let sorted = marks?.sorted { $0.type < $1.type }
        self.marks = (sorted?.isEmpty ?? true) ? nil : sorted
    }

    public init(_ type: DocSchema.Node, attrs: [String: JSONValue]? = nil, _ content: [PMNode] = []) {
        self.init(type: type.rawValue, attrs: attrs, content: content)
    }

    public static func text(_ text: String, marks: [PMMark] = []) -> PMNode {
        PMNode(type: "text", text: text, marks: marks)
    }

    public var isText: Bool { type == "text" }
    public var children: [PMNode] { content ?? [] }
    public var nodeType: DocSchema.Node? { DocSchema.Node(rawValue: type) }

    /// Inline size in ProseMirror units: text counts UTF-16 code units, other inline nodes count 1.
    var inlineSize: Int { isText ? (text ?? "").utf16.count : 1 }

    /// Plain text of the node (inline leaves contribute nothing).
    public var textContent: String {
        if isText { return text ?? "" }
        return children.map(\.textContent).joined()
    }

    /// Returns a copy with marks sorted and adjacent text nodes with equal marks merged.
    public func normalized() -> PMNode {
        if isText { return PMNode.text(text ?? "", marks: marks ?? []) }
        var merged: [PMNode] = []
        for child in children.map({ $0.normalized() }) {
            if child.isText, (child.text ?? "").isEmpty { continue }
            if child.isText, let last = merged.last, last.isText, last.marks == child.marks {
                merged[merged.count - 1].text = (last.text ?? "") + (child.text ?? "")
            } else {
                merged.append(child)
            }
        }
        return PMNode(type: type, attrs: attrs, content: merged)
    }

    /// Node at a child-index path.
    public subscript(path path: [Int]) -> PMNode? {
        var node = self
        for i in path {
            guard i >= 0, i < node.children.count else { return nil }
            node = node.children[i]
        }
        return node
    }

    public static func decode(json data: Data) throws -> PMNode {
        try JSONDecoder().decode(PMNode.self, from: data).normalized()
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
