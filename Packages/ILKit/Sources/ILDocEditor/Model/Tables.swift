import Foundation
import ILDocModel

/// Table structure commands (prosemirror-tables `addRowAfter`, `deleteRow`, `addColumnAfter`,
/// `deleteColumn`), as pure transforms of a `table` node. Merged cells (colspan/rowspan > 1) are
/// rendered but not split by these commands in the prototype.
public enum Tables {
    static func emptyCell(_ type: String = "tableCell") -> PMNode {
        PMNode(type: type, attrs: ["colspan": 1, "rowspan": 1], content: [PMNode(type: "paragraph")])
    }

    public static func newTable(rows: Int, columns: Int, withHeaderRow: Bool = true) -> PMNode {
        let rowNodes = (0..<max(rows, 1)).map { r in
            PMNode(type: "tableRow", content: (0..<max(columns, 1)).map { _ in
                emptyCell(withHeaderRow && r == 0 ? "tableHeader" : "tableCell")
            })
        }
        return PMNode(type: "table", content: rowNodes)
    }

    public static func columnCount(_ table: PMNode) -> Int {
        table.children.map { $0.children.reduce(0) { $0 + Int($1.attrs?["colspan"]?.numberValue ?? 1) } }.max() ?? 0
    }

    /// Inserts an empty row at `index` (0...rows).
    public static func insertRow(_ table: inout PMNode, at index: Int) {
        let row = PMNode(type: "tableRow", content: (0..<max(columnCount(table), 1)).map { _ in emptyCell() })
        var rows = table.children
        rows.insert(row, at: min(max(index, 0), rows.count))
        table.content = rows
    }

    /// Removes row `index`; returns false if it's the last row (delete the table instead).
    @discardableResult
    public static func removeRow(_ table: inout PMNode, at index: Int) -> Bool {
        guard table.children.count > 1, table.children.indices.contains(index) else { return false }
        var rows = table.children
        rows.remove(at: index)
        table.content = rows
        return true
    }

    /// Inserts an empty column at `index` in every row (a header cell in header rows).
    public static func insertColumn(_ table: inout PMNode, at index: Int) {
        table.content = table.children.map { row in
            var cells = row.children
            let header = !cells.isEmpty && cells.allSatisfy { $0.type == "tableHeader" }
            cells.insert(emptyCell(header ? "tableHeader" : "tableCell"), at: min(max(index, 0), cells.count))
            return PMNode(type: row.type, attrs: row.attrs, content: cells)
        }
    }

    @discardableResult
    public static func removeColumn(_ table: inout PMNode, at index: Int) -> Bool {
        guard columnCount(table) > 1 else { return false }
        table.content = table.children.map { row in
            var cells = row.children
            if cells.indices.contains(index) { cells.remove(at: index) }
            return PMNode(type: row.type, attrs: row.attrs, content: cells)
        }
        return true
    }
}
