import Foundation
import ILDocModel

/// A rectangle of grid positions in a table (`bottom` and `right` exclusive), as in
/// prosemirror-tables' `Rect`.
public struct CellRect: Hashable, Sendable {
    public var top: Int, left: Int, bottom: Int, right: Int
    public init(top: Int, left: Int, bottom: Int, right: Int) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
    public var height: Int { bottom - top }
    public var width: Int { right - left }
    func contains(row: Int, column: Int) -> Bool { row >= top && row < bottom && column >= left && column < right }
    func intersects(_ other: CellRect) -> Bool {
        top < other.bottom && other.top < bottom && left < other.right && other.left < right
    }
    func union(_ other: CellRect) -> CellRect {
        CellRect(top: min(top, other.top), left: min(left, other.left), bottom: max(bottom, other.bottom), right: max(right, other.right))
    }
}

/// Where each cell of a table sits on the grid, with `colspan`/`rowspan` as prosemirror-tables
/// stores them (`TableMap`). A cell is addressed by its row and its index in that row's content;
/// grid positions no cell covers are holes (a ragged table, e.g. after concurrent "add row" +
/// "add column").
public struct TableMap: Equatable, Sendable {
    public struct Cell: Hashable, Sendable {
        public var row: Int
        public var index: Int
        public init(row: Int, index: Int) { self.row = row; self.index = index }
    }

    public let width: Int
    public let height: Int
    /// `grid[row][column]`: the cell covering that position, nil for a hole.
    public let grid: [[Cell?]]
    /// Each cell's rectangle.
    public let rects: [Cell: CellRect]

    public init(_ table: PMNode) {
        let rows = table.children
        var occupied: [[Cell?]] = Array(repeating: [], count: rows.count)
        var rects: [Cell: CellRect] = [:]
        func ensure(_ r: Int, _ c: Int) {
            while occupied[r].count <= c { occupied[r].append(nil) }
        }
        for (r, row) in rows.enumerated() {
            var column = 0
            for (i, cell) in row.children.enumerated() {
                ensure(r, column)
                while column < occupied[r].count, occupied[r][column] != nil { column += 1 }
                let colspan = cell.colspan, rowspan = min(cell.rowspan, rows.count - r)
                let ref = Cell(row: r, index: i)
                rects[ref] = CellRect(top: r, left: column, bottom: r + rowspan, right: column + colspan)
                for dr in 0..<rowspan {
                    for dc in 0..<colspan {
                        ensure(r + dr, column + dc)
                        // A collision (overlapping spans) keeps the first cell, like fixTables.
                        if occupied[r + dr][column + dc] == nil { occupied[r + dr][column + dc] = ref }
                    }
                }
                column += colspan
            }
        }
        let width = occupied.map(\.count).max() ?? 0
        self.width = width
        self.height = rows.count
        self.grid = occupied.map { $0 + Array(repeating: nil, count: width - $0.count) }
        self.rects = rects
    }

    public func cell(atRow row: Int, column: Int) -> Cell? {
        guard grid.indices.contains(row), grid[row].indices.contains(column) else { return nil }
        return grid[row][column]
    }

    /// Grid positions no cell covers, per row.
    public var holes: [Int] { grid.map { $0.filter { $0 == nil }.count } }
    public var isRagged: Bool { holes.contains { $0 > 0 } }

    /// The smallest rectangle holding both cells that no merged cell sticks out of
    /// (prosemirror-tables `CellSelection` rectangles).
    public func rect(enclosing a: Cell, _ b: Cell) -> CellRect? {
        guard let ra = rects[a], let rb = rects[b] else { return nil }
        var rect = ra.union(rb)
        var grew = true
        while grew {
            grew = false
            for cell in cells(in: rect) {
                guard let r = rects[cell] else { continue }
                let bigger = rect.union(r)
                if bigger != rect { rect = bigger; grew = true }
            }
        }
        return rect
    }

    /// Cells overlapping `rect`, in reading order (row, then column).
    public func cells(in rect: CellRect) -> [Cell] {
        var seen = Set<Cell>(), out: [Cell] = []
        for r in max(rect.top, 0)..<min(rect.bottom, height) {
            for c in max(rect.left, 0)..<min(rect.right, width) {
                if let cell = grid[r][c], seen.insert(cell).inserted { out.append(cell) }
            }
        }
        return out
    }

    /// Column widths in points from `colwidth` (nil where no cell of span 1 sets one). Like the
    /// website's `columnResizing`, a spanning cell's `colwidth` array gives one width per column.
    public func columnWidths(_ table: PMNode) -> [CGFloat?] {
        var widths: [CGFloat?] = Array(repeating: nil, count: width)
        for (cell, rect) in rects.sorted(by: { ($0.value.width, $0.key.row, $0.key.index) < ($1.value.width, $1.key.row, $1.key.index) }) {
            guard let node = table[path: [cell.row, cell.index]], let list = node.colwidth else { continue }
            for (k, value) in list.enumerated() where rect.left + k < width && value > 0 && widths[rect.left + k] == nil {
                widths[rect.left + k] = CGFloat(value)
            }
        }
        return widths
    }
}

extension PMNode {
    var colspan: Int { max(Int(attrs?["colspan"]?.numberValue ?? 1), 1) }
    var rowspan: Int { max(Int(attrs?["rowspan"]?.numberValue ?? 1), 1) }
    /// `colwidth`: one width per spanned column (0 = unset), or nil.
    var colwidth: [Int]? {
        guard case .array(let values)? = attrs?["colwidth"] else { return nil }
        return values.map { Int($0.numberValue ?? 0) }
    }
}

/// A table as a list of placed cells, so structure commands are rectangle arithmetic and the
/// rows are rebuilt from it afterwards (cells keep their content and other attributes).
struct TableLayout {
    struct Placed {
        var node: PMNode
        var rect: CellRect
    }

    var cells: [Placed]
    var height: Int
    var rowAttrs: [[String: JSONValue]?]
    var tableAttrs: [String: JSONValue]?

    init(_ table: PMNode) {
        let map = TableMap(table)
        cells = map.rects.sorted { ($0.key.row, $0.key.index) < ($1.key.row, $1.key.index) }.compactMap { cell, rect in
            table[path: [cell.row, cell.index]].map { Placed(node: $0, rect: rect) }
        }
        height = map.height
        rowAttrs = table.children.map(\.attrs)
        tableAttrs = table.attrs
    }

    var width: Int { cells.map(\.rect.right).max() ?? 0 }

    func covering(row: Int, column: Int) -> Int? {
        cells.firstIndex { $0.rect.contains(row: row, column: column) }
    }

    /// Rows rebuilt from the placements: each row holds the cells that start in it, by column.
    func table() -> PMNode {
        let rows = (0..<height).map { r -> PMNode in
            let starting = cells.filter { $0.rect.top == r }.sorted { $0.rect.left < $1.rect.left }
            return PMNode(type: "tableRow", attrs: rowAttrs[safe: r] ?? nil, content: starting.map { placed in
                var node = placed.node
                var attrs = node.attrs ?? [:]
                attrs["colspan"] = .number(Double(placed.rect.width))
                attrs["rowspan"] = .number(Double(placed.rect.height))
                if var widths = node.colwidth {
                    widths = Array(widths.prefix(placed.rect.width)) + Array(repeating: 0, count: max(placed.rect.width - widths.count, 0))
                    attrs["colwidth"] = widths.allSatisfy { $0 == 0 } ? nil : .array(widths.map { .number(Double($0)) })
                }
                node.attrs = attrs.filter { !$0.value.isNull }
                return node
            })
        }
        return PMNode(type: "table", attrs: tableAttrs, content: rows)
    }

    func isHeaderRow(_ r: Int) -> Bool {
        let row = cells.filter { $0.rect.top == r }
        return !row.isEmpty && row.allSatisfy { $0.node.type == "tableHeader" }
    }

    func isHeaderColumn(_ c: Int) -> Bool {
        let column = cells.filter { $0.rect.left == c }
        return !column.isEmpty && column.allSatisfy { $0.node.type == "tableHeader" }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
