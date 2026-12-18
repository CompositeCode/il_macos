import Foundation
import ILDocModel

/// Table structure commands as pure transforms of a `table` node, following prosemirror-tables
/// (`addRowBefore/After`, `deleteRow`, `addColumnBefore/After`, `deleteColumn`, `mergeCells`,
/// `splitCell`, `toggleHeaderRow/Column`, `deleteCellSelection`, column resizing). Merged cells
/// (`colspan`/`rowspan`) are handled on the grid (`TableMap`): a row or column inserted through a
/// merged cell widens it, and deleting one shrinks it.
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

    /// Width of the grid in columns (merged cells count every column they span).
    public static func columnCount(_ table: PMNode) -> Int { TableMap(table).width }

    // MARK: Rows

    /// Inserts an empty row at grid row `index` (0...rows). Cells spanning across it grow.
    public static func insertRow(_ table: inout PMNode, at index: Int) {
        var layout = TableLayout(table)
        let index = min(max(index, 0), layout.height)
        let width = max(layout.width, 1)
        for k in layout.cells.indices {
            let rect = layout.cells[k].rect
            if rect.top >= index { layout.cells[k].rect.top += 1; layout.cells[k].rect.bottom += 1 }
            else if rect.bottom > index { layout.cells[k].rect.bottom += 1 }
        }
        // The new row is a body row, even next to the header row (prosemirror-tables `addRow`);
        // a header column stays a header column.
        let reference = index > 0 ? index - 1 : index + 1
        for c in 0..<width where layout.covering(row: index, column: c) == nil {
            let header = layout.isHeaderColumn(c) && !layout.isHeaderRow(reference) && layout.height > 0
            layout.cells.append(.init(node: emptyCell(header ? "tableHeader" : "tableCell"),
                                      rect: CellRect(top: index, left: c, bottom: index + 1, right: c + 1)))
        }
        layout.rowAttrs.insert(nil, at: min(index, layout.rowAttrs.count))
        layout.height += 1
        table = layout.table()
    }

    /// Removes grid row `index`; returns false if it's the last row (delete the table instead).
    @discardableResult
    public static func removeRow(_ table: inout PMNode, at index: Int) -> Bool {
        var layout = TableLayout(table)
        guard layout.height > 1, index >= 0, index < layout.height else { return false }
        layout.cells = layout.cells.compactMap { placed in
            var placed = placed
            if placed.rect.top > index { placed.rect.top -= 1; placed.rect.bottom -= 1 }
            else if placed.rect.bottom > index {
                if placed.rect.height == 1 { return nil }
                placed.rect.bottom -= 1
            }
            return placed
        }
        if layout.rowAttrs.indices.contains(index) { layout.rowAttrs.remove(at: index) }
        layout.height -= 1
        table = layout.table()
        return true
    }

    // MARK: Columns

    /// Inserts an empty column at grid column `index` (header cells in header rows). Cells
    /// spanning across it grow.
    public static func insertColumn(_ table: inout PMNode, at index: Int) {
        var layout = TableLayout(table)
        let index = min(max(index, 0), layout.width)
        for k in layout.cells.indices {
            let rect = layout.cells[k].rect
            if rect.left >= index { layout.cells[k].rect.left += 1; layout.cells[k].rect.right += 1 }
            else if rect.right > index {
                layout.cells[k].rect.right += 1
                if var widths = layout.cells[k].node.colwidth {
                    widths.insert(0, at: min(index - rect.left, widths.count))
                    layout.cells[k].node.attrs?["colwidth"] = .array(widths.map { .number(Double($0)) })
                }
            }
        }
        for r in 0..<layout.height where layout.covering(row: r, column: index) == nil {
            layout.cells.append(.init(node: emptyCell(layout.isHeaderRow(r) ? "tableHeader" : "tableCell"),
                                      rect: CellRect(top: r, left: index, bottom: r + 1, right: index + 1)))
        }
        table = layout.table()
    }

    @discardableResult
    public static func removeColumn(_ table: inout PMNode, at index: Int) -> Bool {
        var layout = TableLayout(table)
        guard layout.width > 1, index >= 0, index < layout.width else { return false }
        layout.cells = layout.cells.compactMap { placed in
            var placed = placed
            if placed.rect.left > index { placed.rect.left -= 1; placed.rect.right -= 1 }
            else if placed.rect.right > index {
                if placed.rect.width == 1 { return nil }
                if var widths = placed.node.colwidth, widths.indices.contains(index - placed.rect.left) {
                    widths.remove(at: index - placed.rect.left)
                    placed.node.attrs?["colwidth"] = .array(widths.map { .number(Double($0)) })
                }
                placed.rect.right -= 1
            }
            return placed
        }
        table = layout.table()
        return true
    }

    // MARK: Merged cells

    /// Merges the cells of `rect` into its top-left cell (`mergeCells`): it spans the rectangle and
    /// holds the content of every non-empty cell. False if a merged cell sticks out of `rect` or
    /// the rectangle is a single cell.
    @discardableResult
    public static func mergeCells(_ table: inout PMNode, _ rect: CellRect) -> Bool {
        var layout = TableLayout(table)
        let inside = layout.cells.indices.filter { layout.cells[$0].rect.intersects(rect) }
        guard inside.count > 1,
              inside.allSatisfy({ let r = layout.cells[$0].rect; return r.top >= rect.top && r.left >= rect.left && r.bottom <= rect.bottom && r.right <= rect.right })
        else { return false }
        let ordered = inside.sorted { (layout.cells[$0].rect.top, layout.cells[$0].rect.left) < (layout.cells[$1].rect.top, layout.cells[$1].rect.left) }
        guard let first = ordered.first else { return false }
        var merged = layout.cells[first].node
        let content = ordered.flatMap { k -> [PMNode] in
            let node = layout.cells[k].node
            return isEmptyCell(node) ? [] : node.children
        }
        merged.content = content.isEmpty ? [PMNode(type: "paragraph")] : content
        // One width per column, taken from the cells along the top edge.
        var widths: [Int] = []
        var anyWidth = false
        for c in rect.left..<rect.right {
            let top = layout.cells.first { $0.rect.top == rect.top && $0.rect.contains(row: rect.top, column: c) }
            let w = top.flatMap { $0.node.colwidth?[safe: c - $0.rect.left] } ?? 0
            anyWidth = anyWidth || w > 0
            widths.append(w)
        }
        merged.attrs?["colwidth"] = anyWidth ? .array(widths.map { .number(Double($0)) }) : nil
        if merged.attrs?["colwidth"] == nil { merged.attrs?.removeValue(forKey: "colwidth") }
        let mergedPlacement = TableLayout.Placed(node: merged, rect: rect)
        layout.cells = layout.cells.enumerated().filter { !inside.contains($0.offset) }.map(\.element) + [mergedPlacement]
        table = layout.table()
        return true
    }

    /// Splits a merged cell back into single cells (`splitCell`): the content stays in the top-left
    /// one; the others are empty cells of the same type.
    @discardableResult
    public static func splitCell(_ table: inout PMNode, row: Int, column: Int) -> Bool {
        var layout = TableLayout(table)
        guard let k = layout.covering(row: row, column: column) else { return false }
        let placed = layout.cells[k]
        guard placed.rect.width > 1 || placed.rect.height > 1 else { return false }
        let widths = placed.node.colwidth
        func withWidth(_ node: PMNode, _ c: Int) -> PMNode {
            var node = node
            if let w = widths?[safe: c - placed.rect.left], w > 0 { node.attrs?["colwidth"] = .array([.number(Double(w))]) }
            else { node.attrs?.removeValue(forKey: "colwidth") }
            return node
        }
        var replacements: [TableLayout.Placed] = []
        for r in placed.rect.top..<placed.rect.bottom {
            for c in placed.rect.left..<placed.rect.right {
                let node = (r == placed.rect.top && c == placed.rect.left) ? placed.node : emptyCell(placed.node.type)
                replacements.append(.init(node: withWidth(node, c), rect: CellRect(top: r, left: c, bottom: r + 1, right: c + 1)))
            }
        }
        layout.cells.remove(at: k)
        layout.cells += replacements
        table = layout.table()
        return true
    }

    // MARK: Header row and column

    /// The first row's cells become headers, or body cells if they already are (`toggleHeaderRow`).
    public static func toggleHeaderRow(_ table: inout PMNode) {
        var layout = TableLayout(table)
        let makeHeader = !layout.isHeaderRow(0)
        for k in layout.cells.indices where layout.cells[k].rect.top == 0 {
            layout.cells[k].node.type = makeHeader ? "tableHeader" : (layout.cells[k].rect.left == 0 && layout.isHeaderColumnBelowFirstRow ? "tableHeader" : "tableCell")
        }
        table = layout.table()
    }

    /// The first column's cells become headers, or body cells (`toggleHeaderColumn`).
    public static func toggleHeaderColumn(_ table: inout PMNode) {
        var layout = TableLayout(table)
        let makeHeader = !layout.isHeaderColumn(0)
        let headerRow = layout.isHeaderRow(0)
        for k in layout.cells.indices where layout.cells[k].rect.left == 0 {
            layout.cells[k].node.type = makeHeader || (headerRow && layout.cells[k].rect.top == 0) ? "tableHeader" : "tableCell"
        }
        table = layout.table()
    }

    public static func hasHeaderRow(_ table: PMNode) -> Bool { TableLayout(table).isHeaderRow(0) }
    public static func hasHeaderColumn(_ table: PMNode) -> Bool { TableLayout(table).isHeaderColumn(0) }

    // MARK: Contents

    /// Empties every cell in `rect` (`deleteCellSelection`). False when nothing changed.
    @discardableResult
    public static func clearCells(_ table: inout PMNode, _ rect: CellRect) -> Bool {
        let map = TableMap(table)
        var changed = false
        for cell in map.cells(in: rect) {
            guard let node = table[path: [cell.row, cell.index]], !isEmptyCell(node) else { continue }
            table.update(at: [cell.row, cell.index]) { $0.content = [PMNode(type: "paragraph")] }
            changed = true
        }
        return changed
    }

    /// The cells of `rect` as a table of their own (copying a cell selection). Merged cells
    /// sticking out are clipped to the rectangle.
    public static func subTable(_ table: PMNode, _ rect: CellRect) -> PMNode {
        let layout = TableLayout(table)
        var sub = layout
        sub.cells = layout.cells.compactMap { placed in
            guard placed.rect.intersects(rect) else { return nil }
            let r = placed.rect
            let clipped = CellRect(top: max(r.top, rect.top) - rect.top, left: max(r.left, rect.left) - rect.left,
                                   bottom: min(r.bottom, rect.bottom) - rect.top, right: min(r.right, rect.right) - rect.left)
            return .init(node: placed.node, rect: clipped)
        }
        sub.height = rect.height
        sub.rowAttrs = Array(layout.rowAttrs[max(rect.top, 0)..<min(rect.bottom, layout.rowAttrs.count)])
        return sub.table()
    }

    /// Writes `source`'s cells over `table` starting at grid position (`row`, `column`), adding
    /// rows and columns as needed (pasting cells, prosemirror-tables `insertCells`). Returns the
    /// rectangle written.
    @discardableResult
    public static func pasteCells(_ table: inout PMNode, _ source: PMNode, row: Int, column: Int) -> CellRect {
        let src = TableMap(source)
        while TableMap(table).height < row + src.height { insertRow(&table, at: TableMap(table).height) }
        while TableMap(table).width < column + src.width { insertColumn(&table, at: TableMap(table).width) }
        let target = CellRect(top: row, left: column, bottom: row + src.height, right: column + src.width)
        // Single cells under the pasted area, then the source's content cell by cell.
        var map = TableMap(table)
        for cell in map.cells(in: target) {
            if let rect = map.rects[cell], rect.width > 1 || rect.height > 1 { splitCell(&table, row: rect.top, column: rect.left) }
            map = TableMap(table)
        }
        for r in 0..<src.height {
            for c in 0..<src.width {
                guard let from = src.cell(atRow: r, column: c), src.rects[from]?.top == r, src.rects[from]?.left == c,
                      let node = source[path: [from.row, from.index]], let to = map.cell(atRow: row + r, column: column + c) else { continue }
                table.update(at: [to.row, to.index]) { $0.content = node.content ?? [PMNode(type: "paragraph")] }
            }
        }
        return target
    }

    // MARK: Column widths

    /// Sets the width of grid column `column` on every cell covering it (prosemirror-tables
    /// `columnResizing` writes `colwidth` the same way). `nil` clears it.
    public static func setColumnWidth(_ table: inout PMNode, column: Int, width: Int?) {
        var layout = TableLayout(table)
        for k in layout.cells.indices where layout.cells[k].rect.left <= column && layout.cells[k].rect.right > column {
            let placed = layout.cells[k]
            var widths = placed.node.colwidth ?? Array(repeating: 0, count: placed.rect.width)
            if widths.count < placed.rect.width { widths += Array(repeating: 0, count: placed.rect.width - widths.count) }
            widths[column - placed.rect.left] = max(width ?? 0, 0)
            var attrs = placed.node.attrs ?? [:]
            attrs["colwidth"] = widths.allSatisfy { $0 == 0 } ? nil : .array(widths.map { .number(Double($0)) })
            layout.cells[k].node.attrs = attrs.filter { !$0.value.isNull }
        }
        table = layout.table()
    }

    static func isEmptyCell(_ cell: PMNode) -> Bool {
        cell.children.allSatisfy { $0.type == "paragraph" && $0.children.isEmpty }
    }
}

private extension TableLayout {
    /// Whether the first column below the first row is all headers (a header column).
    var isHeaderColumnBelowFirstRow: Bool {
        let column = cells.filter { $0.rect.left == 0 && $0.rect.top > 0 }
        return !column.isEmpty && column.allSatisfy { $0.node.type == "tableHeader" }
    }
}
