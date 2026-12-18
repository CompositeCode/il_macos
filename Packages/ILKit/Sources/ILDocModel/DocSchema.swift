import Foundation

/// The InterlinedList document schema this build implements (`/v1/doc-schema.json`).
///
/// If the server's `schema_version` differs, the document must open read-only (spec 7.3 step 5).
public enum DocSchema {
    public static let version = "2c49a993b4be5d6b"
    /// The Yjs root: `ydoc.getXmlFragment("default")`.
    public static let rootFragment = "default"

    public enum Node: String, CaseIterable, Sendable {
        case doc, paragraph, heading, blockquote, bulletList, orderedList, listItem
        case taskList, taskItem, codeBlock, horizontalRule, hardBreak, image
        case table, tableRow, tableCell, tableHeader, ilEmbed, text

        /// Blocks whose content is inline (they become one line in the text buffer).
        public var isTextblock: Bool { self == .paragraph || self == .heading || self == .codeBlock }
        /// Block leaves, shown as a single attachment character on their own line.
        public var isBlockLeaf: Bool { self == .horizontalRule || self == .ilEmbed }
        /// Inline leaves, stored as `Y.XmlElement` siblings of the `Y.XmlText` runs.
        public var isInlineLeaf: Bool { self == .hardBreak || self == .image }
        /// Whether marks are allowed in this textblock (`codeBlock` has `marks: ""`).
        public var allowsMarks: Bool { self != .codeBlock }

        /// Attribute defaults from the contract (Tiptap writes them explicitly, nulls omitted).
        public var defaultAttrs: [String: JSONValue] {
            switch self {
            case .heading: return ["level": 1]
            case .orderedList: return ["start": 1]
            case .taskItem: return ["checked": false]
            case .tableCell, .tableHeader: return ["colspan": 1, "rowspan": 1]
            default: return [:]
            }
        }
    }

    public enum Mark: String, CaseIterable, Sendable {
        case link, bold, code, italic, strike, underline

        /// `code` excludes every other mark (`excludes: "_"`).
        public var excludesOthers: Bool { self == .code }

        /// Default attributes the web editor stores with the mark.
        public var defaultAttrs: [String: JSONValue] {
            switch self {
            case .link: return ["href": nil, "target": "_blank", "rel": "noopener noreferrer nofollow", "class": nil, "title": nil]
            default: return [:]
            }
        }
    }

    /// y-prosemirror stores overlapping marks as `name--hash`; none in this schema overlap, but
    /// strip the suffix when reading so such data is still understood.
    static func markName(fromYAttribute key: String) -> String {
        if let range = key.range(of: "--") { return String(key[..<range.lowerBound]) }
        return key
    }
}
