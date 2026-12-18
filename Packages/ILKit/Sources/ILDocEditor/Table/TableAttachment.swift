import AppKit
import ILDocModel
import OSLog

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor.Table")

/// A table in the main editor: one U+FFFC line whose attachment view is a grid of cells.
/// TextKit 2 has no `NSTextTable`, so a cell being edited is its own `DocTextView` with its own
/// `DocumentModelBridge` scoped to the cell's path (`table/row/cell`), bound to the same Yjs
/// document. Cell text therefore gets every editing rule the main editor has (marks, lists,
/// IME, undo), and concurrent edits merge per character.
///
/// **Lazy editors:** cells whose content is only textblocks are drawn as static text until they're
/// clicked, focused by the keyboard, searched or edited in code; only then is their editor made.
/// A 200 × 10 table therefore opens without 2,000 text views (see `TablePerformanceTests`).
@MainActor
final class TableAttachment: ViewAttachment {
    /// Make every cell's editor up front (the prototype's behaviour; kept for measurement).
    static var eagerCellEditors = false

    weak var host: DocumentModelBridge?
    /// Path of the table relative to the host's scope (kept current by `AttachmentStore.reindex`).
    var path: [Int] = []
    private(set) var table: PMNode
    private(set) var map: TableMap
    private var editors: [[DocumentModelBridge?]] = []
    private(set) weak var gridView: TableGridView?
    /// The cell editor arrow keys, Tab or a click last moved into.
    weak var lastFocused: DocumentModelBridge?

    /// A rectangle of selected cells (prosemirror-tables `CellSelection`): anchor and head cells.
    private(set) var cellSelection: (anchor: TableMap.Cell, head: TableMap.Cell)?

    override init(node: PMNode) {
        table = node
        map = TableMap(node)
        super.init(node: node)
        editors = node.children.map { Array(repeating: nil, count: $0.children.count) }
    }

    var rowCount: Int { table.children.count }
    /// Cells in row `row` (its content, not grid columns: merged cells count once).
    func columnCount(row: Int) -> Int { table.children.indices.contains(row) ? table.children[row].children.count : 0 }
    var gridWidth: Int { map.width }

    /// Absolute path of a cell, or nil once it no longer exists.
    func cellPath(row: Int, column: Int) -> [Int]? {
        guard let host, let scope = host.scope, row < rowCount, column < columnCount(row: row) else { return nil }
        return scope + path + [row, column]
    }

    func existingEditor(row: Int, column: Int) -> DocumentModelBridge? {
        editors[safe: row]?[safe: column] ?? nil
    }

    var allEditors: [DocumentModelBridge] { editors.flatMap { $0.compactMap { $0 } } }

    /// The editor of one cell, made on first use (focus, a click, Find, tests, remote updates
    /// don't need one).
    func editor(row: Int, column: Int) -> DocumentModelBridge? {
        guard let host, row < rowCount, column < columnCount(row: row) else { return nil }
        if let existing = editors[row][column] { return existing }
        do {
            let bridge = try DocumentModelBridge(document: host.document, scope: { [weak self] in self?.cellPath(row: row, column: column) },
                                                 isCellEditor: true, theme: host.theme)
            bridge.cell = .init(self, row, column)
            editors[row][column] = bridge
            gridView?.adopt(bridge.textView)
            return bridge
        } catch {
            logger.error("Cell editor failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Whether a cell can be drawn as static text (only textblocks, no inline images).
    func isStaticCell(row: Int, column: Int) -> Bool {
        guard !Self.eagerCellEditors, let cell = table[path: [row, column]] else { return false }
        return cell.children.allSatisfy { block in
            block.isTextblock && block.children.allSatisfy { $0.isText || $0.type == "hardBreak" }
        }
    }

    /// The cell's text as its editor's buffer would hold it (Find searches cells without editors).
    func cellText(row: Int, column: Int) -> String {
        if let editor = existingEditor(row: row, column: column) { return editor.text }
        guard let cell = table[path: [row, column]] else { return "" }
        return cell.linePaths().map { path -> String in
            guard let node = cell[path: path] else { return "" }
            return (node.isTextblock ? LineRenderer.plainText(node) : BlockRenderer.objectReplacement) + "\n"
        }.joined()
    }

    /// The table changed in the model (a remote update, a structure command). Editors of cells that
    /// still exist are kept, so focus and selection survive; their content refreshes itself.
    func update(table newTable: PMNode) {
        let shapeChanged = newTable.children.map(\.children.count) != table.children.map(\.children.count)
            || newTable.children.indices.contains { r in
                zip(newTable.children[r].children, table.children[r].children).contains { $0.attrs != $1.attrs || $0.type != $1.type }
            }
        var changedCells: [TableMap.Cell] = []
        if !shapeChanged {
            for (r, row) in newTable.children.enumerated() where row != table.children[r] {
                for (c, cell) in row.children.enumerated() where cell != table.children[r].children[c] {
                    changedCells.append(TableMap.Cell(row: r, index: c))
                }
            }
        }
        table = newTable
        map = TableMap(newTable)
        if shapeChanged {
            let dropped = editors.enumerated().flatMap { r, row in
                row.enumerated().compactMap { c, editor in (r < newTable.children.count && c < newTable.children[r].children.count) ? nil : editor }
            }
            dropped.forEach { $0.detach() }
            editors = newTable.children.enumerated().map { r, row in
                (0..<row.children.count).map { c in r < editors.count && c < editors[r].count ? editors[r][c] : nil }
            }
            // Re-read kept editors: their path may now point at different content.
            for row in editors { for editor in row { try? editor?.reload() } }
            if let selection = cellSelection, map.rects[selection.anchor] == nil || map.rects[selection.head] == nil { cellSelection = nil }
            gridView?.rebuild()
        } else {
            // Same grid: only the changed cells are measured and drawn again.
            gridView?.cellsChanged(changedCells)
        }
        invalidateLayout()
    }

    func invalidateLayout() {
        guard let host, let layout = host.textView.textLayoutManager, let content = host.textView.textContentStorage,
              let top = path.first, let offset = host.offset(forTopBlock: top),
              let start = content.location(content.documentRange.location, offsetBy: offset),
              let end = content.location(start, offsetBy: 1),
              let range = NSTextRange(location: start, end: end) else { return }
        layout.invalidateLayout(for: range)
    }

    override func makeView() -> NSView {
        let view = TableGridView(attachment: self)
        gridView = view
        // The line was measured before the view existed: measure again with real cell heights.
        Task { @MainActor [weak self] in self?.invalidateLayout() }
        return view
    }

    override func size(forWidth width: CGFloat) -> CGSize {
        if let gridView { return gridView.fittingSize(forWidth: width) }
        return CGSize(width: width, height: CGFloat(max(rowCount, 1)) * 30 + TableGridView.gutter)
    }

    // MARK: Structure commands (prosemirror-tables), on grid rows and columns

    @discardableResult func insertRow(at index: Int) -> Bool {
        command { Tables.insertRow(&$0, at: index); return true }
    }
    @discardableResult func removeRow(at index: Int) -> Bool {
        command { Tables.removeRow(&$0, at: index) }
    }
    @discardableResult func insertColumn(at index: Int) -> Bool {
        command { Tables.insertColumn(&$0, at: index); return true }
    }
    @discardableResult func removeColumn(at index: Int) -> Bool {
        command { Tables.removeColumn(&$0, at: index) }
    }
    @discardableResult func toggleHeaderRow() -> Bool {
        command { Tables.toggleHeaderRow(&$0); return true }
    }
    @discardableResult func toggleHeaderColumn() -> Bool {
        command { Tables.toggleHeaderColumn(&$0); return true }
    }
    @discardableResult func setColumnWidth(_ column: Int, to width: Int?) -> Bool {
        command { Tables.setColumnWidth(&$0, column: column, width: width); return true }
    }
    @discardableResult func mergeSelectedCells() -> Bool {
        guard let rect = selectedRect else { return false }
        let done = command { Tables.mergeCells(&$0, rect) }
        if done { cellSelection = nil; gridView?.needsDisplay = true }
        return done
    }
    @discardableResult func splitCell(row: Int, column: Int) -> Bool {
        guard let rect = map.rects[TableMap.Cell(row: row, index: column)] else { return false }
        return command { Tables.splitCell(&$0, row: rect.top, column: rect.left) }
    }
    @discardableResult func deleteTable() -> Bool {
        guard let host, let top = path.first, path.count == 1 else { return false }
        host.textView.window?.makeFirstResponder(host.textView)
        return host.removeTopBlock(top)
    }

    /// Grid rectangle of a cell given by row and index in the row.
    func rect(row: Int, column: Int) -> CellRect? { map.rects[TableMap.Cell(row: row, index: column)] }

    private func command(_ transform: @escaping (inout PMNode) -> Bool) -> Bool {
        host?.runTableCommand(at: path, transform) ?? false
    }

    /// Tab / Shift-Tab in a cell (`goToNextCell`); Tab in the last cell adds a row, as on the web.
    func focusCell(after row: Int, _ column: Int, forward: Bool) {
        var r = row, c = column + (forward ? 1 : -1)
        if c >= columnCount(row: r) { r += 1; c = 0 }
        if c < 0 { r -= 1; c = max(columnCount(row: r) - 1, 0) }
        if r >= rowCount, forward {
            insertRow(at: map.height)
            r = rowCount - 1; c = 0
        }
        guard r >= 0 else { return }
        focus(row: r, column: c, atEnd: false)
    }

    // MARK: Cell selection

    var selectedRect: CellRect? {
        guard let selection = cellSelection else { return nil }
        return map.rect(enclosing: selection.anchor, selection.head)
    }

    var selectedCells: [TableMap.Cell] { selectedRect.map { map.cells(in: $0) } ?? [] }

    /// Selects the rectangle between two cells (row, index in row). The grid takes the keyboard.
    func selectCells(from anchor: (row: Int, column: Int), to head: (row: Int, column: Int)) {
        let a = TableMap.Cell(row: anchor.row, index: anchor.column), h = TableMap.Cell(row: head.row, index: head.column)
        guard map.rects[a] != nil, map.rects[h] != nil else { return }
        cellSelection = (a, h)
        allEditors.forEach { $0.select(NSRange(location: $0.selectedRange.location, length: 0)) }
        if let gridView {
            gridView.window?.makeFirstResponder(gridView)
            gridView.needsDisplay = true
        }
        host?.onSelectionChanged?()
    }

    func selectAllCells() {
        guard let first = map.cell(atRow: 0, column: 0), let last = map.cell(atRow: map.height - 1, column: map.width - 1) else { return }
        selectCells(from: (first.row, first.index), to: (last.row, last.index))
    }

    func clearCellSelection(focusAnchor: Bool = false) {
        guard let selection = cellSelection else { return }
        cellSelection = nil
        gridView?.needsDisplay = true
        if focusAnchor { focus(row: selection.head.row, column: selection.head.index, atEnd: true) }
    }

    /// Moves the selection's head by one grid step (Shift-arrows), keeping the anchor.
    func extendCellSelection(_ direction: ArrowDirection) {
        guard let selection = cellSelection, let rect = map.rects[selection.head] else { return }
        var r = rect.top, c = rect.left
        switch direction {
        case .up: r = max(rect.top - 1, 0)
        case .down: r = min(rect.bottom, map.height - 1)
        case .left: c = max(rect.left - 1, 0)
        case .right: c = min(rect.right, map.width - 1)
        }
        guard let head = map.cell(atRow: r, column: c) else { return }
        selectCells(from: (selection.anchor.row, selection.anchor.index), to: (head.row, head.index))
    }

    /// Empties the selected cells (Delete, Backspace, Cut).
    @discardableResult func clearSelectedCells() -> Bool {
        guard let rect = selectedRect else { return false }
        return command { Tables.clearCells(&$0, rect) }
    }

    /// The selected cells as a table of their own.
    var selectedSubTable: PMNode? { selectedRect.map { Tables.subTable(table, $0) } }

    /// Copies the selected cells: the editor's own slice (a table), HTML, and tab-separated text.
    @discardableResult
    func copySelectedCells(to pasteboard: NSPasteboard) -> Bool {
        guard let sub = selectedSubTable else { return false }
        pasteboard.clearContents()
        if let json = try? PMNode(type: "doc", content: [sub]).jsonData() { pasteboard.setData(json, forType: .ilDocSlice) }
        pasteboard.setString(HTMLSerializer.html([sub]), forType: .html)
        pasteboard.setString(Self.tabSeparated(sub), forType: .string)
        return true
    }

    /// Plain text of a table: cells separated by tabs, rows by newlines (spreadsheets read it).
    static func tabSeparated(_ table: PMNode) -> String {
        table.children.map { row in
            row.children.map { cell in
                cell.children.map(\.textContent).joined(separator: " ").replacingOccurrences(of: "\t", with: " ")
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    /// Pastes copied cells at the selection's top-left (or at a cell), growing the table as needed.
    /// Returns false when the pasteboard holds no cells.
    @discardableResult
    func pasteCells(from pasteboard: NSPasteboard, at cell: (row: Int, column: Int)? = nil) -> Bool {
        guard let source = Self.cells(from: pasteboard) else { return false }
        let origin: CellRect?
        if let selected = selectedRect { origin = selected }
        else if let cell { origin = rect(row: cell.row, column: cell.column) }
        else { origin = nil }
        guard let origin else { return false }
        var written: CellRect?
        let done = command { table in
            written = Tables.pasteCells(&table, source, row: origin.top, column: origin.left)
            return true
        }
        if done, let written, let a = map.cell(atRow: written.top, column: written.left),
           let h = map.cell(atRow: written.bottom - 1, column: written.right - 1), written.width * written.height > 1 {
            selectCells(from: (a.row, a.index), to: (h.row, h.index))
        }
        return done
    }

    /// Cells on the pasteboard: a copied table slice, or tab-separated text with a tab in it.
    static func cells(from pasteboard: NSPasteboard) -> PMNode? {
        if let data = pasteboard.data(forType: .ilDocSlice), let slice = try? PMNode.decode(json: data),
           slice.children.count == 1, let only = slice.children.first, only.type == "table" { return only }
        guard let text = pasteboard.string(forType: .string), text.contains("\t") else { return nil }
        let rows = text.components(separatedBy: "\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: "\t") }
        let width = rows.map(\.count).max() ?? 0
        return PMNode(type: "table", content: rows.map { values in
            PMNode(type: "tableRow", content: (0..<width).map { c in
                let value = c < values.count ? values[c] : ""
                return PMNode(type: "tableCell", attrs: ["colspan": 1, "rowspan": 1],
                              content: [value.isEmpty ? PMNode(type: "paragraph") : PMNode(type: "paragraph", content: [.text(value)])])
            })
        })
    }
}

extension DocumentModelBridge {
    /// Buffer location of a top-level block.
    func offset(forTopBlock index: Int) -> Int? { blocks.indices.contains(index) ? blocks[index].location : nil }
}
