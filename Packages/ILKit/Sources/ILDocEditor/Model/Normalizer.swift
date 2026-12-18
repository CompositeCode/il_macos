import Foundation
import ILDocModel

/// Keeps a tree valid for the schema after an edit, the way ProseMirror's content expressions and
/// prosemirror-tables' `fixTables` do on the website:
/// - list items start with a paragraph; lists hold only their item type;
/// - quotes, cells and the document are never empty;
/// - tables are rectangular (concurrent "add row" + "add column" can leave a short row);
/// - with `prune`, containers emptied by a deletion are removed.
///
/// Nodes that are already valid are left untouched (same storage), so the diff writer only
/// walks what changed.
public enum Normalizer {
    public static func normalize(_ root: inout PMNode, prune: Bool = false) {
        if let fixed = fix(root, prune: prune) { root = fixed }
        if root.children.isEmpty, root.type == "doc" || root.isCell {
            root = PMNode(type: root.type, attrs: root.attrs, content: [PMNode(type: "paragraph")])
        }
    }

    /// The fixed node, or nil if it was already valid.
    static func fix(_ node: PMNode, prune: Bool) -> PMNode? {
        if node.isText { return nil }
        if node.content?.isEmpty == true {
            // `[]` and `nil` are the same content; Yjs reads back `nil`.
            var tidy = node
            tidy.content = nil
            return fix(tidy, prune: prune) ?? tidy
        }
        guard !node.isTextblock, !node.isBlockLeaf else { return nil }
        var changed = false
        var kids: [PMNode] = []
        for child in node.children {
            let fixed = fix(child, prune: prune)
            if fixed != nil { changed = true }
            let value = fixed ?? child
            if prune, removableWhenEmpty(value), value.children.isEmpty { changed = true; continue }
            kids.append(value)
        }
        switch node.type {
        case "bulletList", "orderedList", "taskList":
            let wanted = node.type == "taskList" ? "taskItem" : "listItem"
            kids = kids.map { kid in
                if kid.type == wanted { return kid }
                changed = true
                if kid.isListItem { return EditorCommands.converted(kid, toItemOf: node.type) }
                return PMNode(type: wanted, attrs: wanted == "taskItem" ? ["checked": false] : nil,
                              content: kid.isTextblock ? [kid] : [PMNode(type: "paragraph"), kid])
            }
        case "listItem", "taskItem":
            if prune, kids.isEmpty { break } // the parent removes it
            if kids.first?.type != "paragraph" {
                changed = true
                if let first = kids.first, first.isTextblock {
                    kids[0] = PMNode(type: "paragraph", content: first.type == "codeBlock" ? Inline.fromPlain(first.children) : first.children)
                } else {
                    kids.insert(PMNode(type: "paragraph"), at: 0)
                }
            }
        case "blockquote":
            if kids.isEmpty, !prune { changed = true; kids = [PMNode(type: "paragraph")] }
        case "tableCell", "tableHeader":
            if kids.isEmpty { changed = true; kids = [PMNode(type: "paragraph")] }
        case "table":
            // prosemirror-tables `fixTables`: fill holes with empty cells (header cells in header
            // rows) and clip row spans that run past the last row. Merged cells count on the grid.
            let candidate = PMNode(type: node.type, attrs: node.attrs, content: kids)
            let map = TableMap(candidate)
            let overlong = candidate.children.enumerated().contains { r, row in row.children.contains { $0.rowspan > kids.count - r } }
            if map.isRagged || overlong {
                changed = true
                var layout = TableLayout(candidate)
                for r in 0..<map.height {
                    let header = layout.isHeaderRow(r)
                    for c in 0..<map.width where map.grid[r][c] == nil {
                        layout.cells.append(.init(node: Tables.emptyCell(header ? "tableHeader" : "tableCell"),
                                                  rect: CellRect(top: r, left: c, bottom: r + 1, right: c + 1)))
                    }
                }
                kids = layout.table().children
            }
        default:
            break
        }
        guard changed else { return nil }
        return PMNode(type: node.type, attrs: node.attrs, content: kids)
    }

    private static func removableWhenEmpty(_ node: PMNode) -> Bool {
        node.isList || node.type == "blockquote" || node.type == "table" || node.type == "tableRow" || node.isListItem
    }
}
