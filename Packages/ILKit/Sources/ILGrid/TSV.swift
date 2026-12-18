import Foundation
import ILCore

/// Tab-separated values as Numbers, Excel and Google Sheets put them on the pasteboard:
/// cells separated by tabs, lines by LF or CRLF, cells containing a tab, newline or quote wrapped in
/// double quotes with `""` for a literal quote. A trailing line break doesn't add an empty row.
public enum TSV {
    public static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var cell = ""
        var inQuotes = false
        var atCellStart = true
        var iterator = Array(text.unicodeScalars)[...]

        func endCell() { row.append(cell); cell = ""; atCellStart = true }
        func endRow() { endCell(); rows.append(row); row = [] }

        while let scalar = iterator.popFirst() {
            if inQuotes {
                if scalar == "\"" {
                    if iterator.first == "\"" { iterator.removeFirst(); cell.unicodeScalars.append("\"") } else { inQuotes = false }
                } else {
                    cell.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where atCellStart:
                inQuotes = true
                atCellStart = false
            case "\t":
                endCell()
            case "\r":
                if iterator.first == "\n" { iterator.removeFirst() }
                endRow()
            case "\n":
                endRow()
            default:
                cell.unicodeScalars.append(scalar)
                atCellStart = false
            }
        }
        // Flush the last line unless the text ended with a line break.
        if !cell.isEmpty || !row.isEmpty || !atCellStart || inQuotes { endRow() }
        return rows
    }

    public static func encode(_ rows: [[String]]) -> String {
        rows.map { $0.map(quoteIfNeeded).joined(separator: "\t") }.joined(separator: "\n")
    }

    static func quoteIfNeeded(_ cell: String) -> String {
        guard cell.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\"" }) else { return cell }
        return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// The changes a paste produces: PATCHes for existing rows and `rows:batch` creates for extra lines.
public struct GridPastePlan: Equatable, Sendable {
    public struct RowUpdate: Equatable, Sendable {
        public var rowIndex: Int
        public var rowID: String
        public var version: Int
        public var changes: [String: JSONValue]
        /// Previous values for the changed keys (`expect`), also what Undo restores.
        public var expect: [String: JSONValue]
    }

    public struct CellError: Equatable, Sendable {
        public var line: Int
        public var column: Int
        public var fieldKey: String
        public var message: String
    }

    public var updates: [RowUpdate] = []
    /// New rows, chunked to the `rows:batch` limit.
    public var newRowBatches: [[[String: JSONValue]]] = []
    public var errors: [CellError] = []
    /// Pasted columns that fell past the last visible column and were dropped.
    public var droppedColumns = 0
    /// Rows not loaded yet (placeholder) can't be patched without their version.
    public var unloadedRows: [Int] = []

    /// All-or-nothing, like the API's batch validation.
    public var isValid: Bool { errors.isEmpty && unloadedRows.isEmpty }
    public var newRowCount: Int { newRowBatches.reduce(0) { $0 + $1.count } }
}

/// Maps a pasted TSV block onto the grid, starting at the anchor cell.
public enum GridPastePlanner {
    public static let batchLimit = 500

    /// - Parameters:
    ///   - cells: parsed TSV.
    ///   - anchorRow / anchorColumn: top-left target cell (column index into `fields`, the visible order).
    ///   - selectedRows: when one value is pasted onto several selected rows, it fills them all.
    ///   - rowCount: rows in the grid; lines past the end become new rows.
    ///   - row: lookup into the windowed cache.
    public static func plan(cells: [[String]], anchorRow: Int, anchorColumn: Int, selectedRows: [Int] = [],
                            fields: [GridField], rowCount: Int, row: (Int) -> GridRow?) -> GridPastePlan {
        var plan = GridPastePlan()
        guard !cells.isEmpty, anchorColumn >= 0, anchorColumn < fields.count else { return plan }

        // Single value onto a multi-row selection → fill down.
        var lines = cells
        var targetRows = Array(anchorRow..<(anchorRow + cells.count))
        if cells.count == 1, cells[0].count == 1, selectedRows.count > 1 {
            targetRows = selectedRows.sorted()
            lines = Array(repeating: cells[0], count: targetRows.count)
        }

        var newRows: [[String: JSONValue]] = []
        for (lineIndex, line) in lines.enumerated() {
            let usable = min(line.count, fields.count - anchorColumn)
            plan.droppedColumns = max(plan.droppedColumns, line.count - usable)
            var values: [String: JSONValue] = [:]
            for column in 0..<usable {
                let field = fields[anchorColumn + column]
                switch CellValueCodec.parse(line[column], for: field) {
                case .success(let value): values[field.key] = value
                case .failure(let error):
                    plan.errors.append(.init(line: lineIndex, column: anchorColumn + column, fieldKey: field.key, message: error.message))
                }
            }
            let target = targetRows[lineIndex]
            if target < rowCount {
                guard let existing = row(target) else { plan.unloadedRows.append(target); continue }
                var changes: [String: JSONValue] = [:]
                var expect: [String: JSONValue] = [:]
                for (key, value) in values where (existing.data[key] ?? .null) != value {
                    changes[key] = value
                    expect[key] = existing.data[key] ?? .null
                }
                if !changes.isEmpty {
                    plan.updates.append(.init(rowIndex: target, rowID: existing.id, version: existing.version, changes: changes, expect: expect))
                }
            } else {
                newRows.append(values.filter { !$0.value.isNull })
            }
        }
        plan.newRowBatches = stride(from: 0, to: newRows.count, by: batchLimit).map {
            Array(newRows[$0..<min($0 + batchLimit, newRows.count)])
        }
        return plan
    }

    /// TSV for the selected rows across the given columns (copy).
    public static func copyText(rows: [Int], fields: [GridField], row: (Int) -> GridRow?) -> String {
        TSV.encode(rows.sorted().map { index in
            fields.map { field in CellValueCodec.clipboardText(row(index)?.data[field.key], for: field) }
        })
    }
}
