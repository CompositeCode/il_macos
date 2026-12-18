import AppKit
import ILCore

/// Intents the grid forwards to its owner. The grid never writes data itself.
public struct DataGridActions {
    public var commit: @MainActor (_ rowIndex: Int, _ key: String, _ value: JSONValue) -> Void
    public var move: @MainActor (_ rowIndexes: [Int], _ direction: GridMoveDirection) -> Void
    public var paste: @MainActor (GridPastePlan) -> Void
    public var sortChanged: @MainActor (GridSort?) -> Void
    public var selectionChanged: @MainActor (IndexSet) -> Void
    /// ⌘⌫ on selected rows.
    public var deleteRows: @MainActor (_ rowIndexes: [Int]) -> Void
    /// The keyboard cell cursor moved (row index and field key), for presence.
    public var focusChanged: @MainActor (_ rowIndex: Int?, _ key: String?) -> Void

    public init(commit: @escaping @MainActor (Int, String, JSONValue) -> Void = { _, _, _ in },
                move: @escaping @MainActor ([Int], GridMoveDirection) -> Void = { _, _ in },
                paste: @escaping @MainActor (GridPastePlan) -> Void = { _ in },
                sortChanged: @escaping @MainActor (GridSort?) -> Void = { _ in },
                selectionChanged: @escaping @MainActor (IndexSet) -> Void = { _ in },
                deleteRows: @escaping @MainActor ([Int]) -> Void = { _ in },
                focusChanged: @escaping @MainActor (Int?, String?) -> Void = { _, _ in }) {
        self.commit = commit
        self.move = move
        self.paste = paste
        self.sortChanged = sortChanged
        self.selectionChanged = selectionChanged
        self.deleteRows = deleteRows
        self.focusChanged = focusChanged
    }
}

/// Owns the scroll view and table, and is their data source and delegate. Bridges the windowed
/// `GridDataSource` to `NSTableView`: reports the visible range as the clip view scrolls, refreshes
/// only visible cells when pages land, and runs the cell cursor and inline editors.
@MainActor
public final class GridTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, GridTableKeyboardHandler, GridCellActions {
    public let scrollView = NSScrollView()
    public var tableView: NSTableView { table }
    let table = GridTableView()

    public private(set) var dataSource: any GridDataSource
    public private(set) var fields: [GridField] = []
    public var actions = DataGridActions()
    public var isEditable = true
    /// Draw each row's cells into one layer (`canDrawSubviewsIntoLayer`). Measured in S-2; set before first display.
    public var flattensRows = false
    /// With `flattensRows`, rasterise rows on a background thread (`CALayer.drawsAsynchronously`).
    public var drawsRowsAsynchronously = false
    public private(set) var sort: GridSort?
    public private(set) var focusedColumn = 0

    public static let rowHeight: CGFloat = 24
    private var editing: (row: Int, column: Int, cell: GridTextCellView)?
    private var lastReportedRange: Range<Int> = 0..<0

    public init(dataSource: any GridDataSource, fields: [GridField]) {
        self.dataSource = dataSource
        super.init()
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = NSSize(width: 0, height: 0)
        // Cells draw their own separators; the table's grid and alternating rows cost ~2 ms/frame (S-2).
        table.gridStyleMask = []
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnSelection = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.headerView = NSTableHeaderView()
        table.dataSource = self
        table.delegate = self
        table.keyboardHandler = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.setAccessibilityLabel("Rows")
        table.setAccessibilityIdentifier("data-grid")

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipViewBoundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        setFields(fields)
        attach(dataSource)
    }

    // MARK: Configuration

    public func setFields(_ newFields: [GridField]) {
        guard newFields != fields else { return }
        fields = newFields
        for column in table.tableColumns { table.removeTableColumn(column) }
        for field in newFields {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(field.key))
            column.title = field.label
            column.width = field.width
            column.minWidth = 40
            column.headerToolTip = "\(field.label) (\(field.type.rawValue)). Click to sort."
            table.addTableColumn(column)
        }
        focusedColumn = min(focusedColumn, max(newFields.count - 1, 0))
        updateSortIndicators()
        table.reloadData()
    }

    public func setDataSource(_ newSource: any GridDataSource) {
        guard newSource !== dataSource else { return }
        dataSource.changeHandler = nil
        dataSource = newSource
        attach(newSource)
    }

    public func setSort(_ newSort: GridSort?) {
        guard newSort != sort else { return }
        sort = newSort
        updateSortIndicators()
    }

    private func attach(_ source: any GridDataSource) {
        source.changeHandler = { [weak self] change in self?.handle(change) }
        table.reloadData()
        reportVisibleRange(force: true)
    }

    /// Fields in on-screen column order (columns can be reordered by dragging headers).
    var visibleFields: [GridField] {
        table.tableColumns.compactMap { column in fields.first { $0.key == column.identifier.rawValue } }
    }

    // MARK: Data source changes

    private func handle(_ change: GridDataSourceChange) {
        switch change {
        case .count:
            table.noteNumberOfRowsChanged()
            reportVisibleRange(force: true)
        case .reset:
            endEditing(commit: false)
            table.reloadData()
            reportVisibleRange(force: true)
        case .rows(let indexes):
            // Reconfigure the visible cells in place; no view churn, no reloadData.
            let visible = table.rows(in: table.visibleRect)
            guard visible.length > 0 else { return }
            for row in indexes.intersection(IndexSet(integersIn: visible.location..<(visible.location + visible.length))) {
                refreshRow(row)
            }
        }
    }

    private func refreshRow(_ row: Int) {
        for columnIndex in 0..<table.numberOfColumns {
            if let editing, editing.row == row, editing.column == columnIndex { continue }
            guard let cell = table.view(atColumn: columnIndex, row: row, makeIfNecessary: false) as? GridCellView else { continue }
            cell.configure(content(row: row, column: columnIndex))
        }
    }

    @objc private func clipViewBoundsChanged(_ notification: Notification) { reportVisibleRange(force: false) }

    func reportVisibleRange(force: Bool) {
        let visible = table.rows(in: table.visibleRect)
        let range = visible.location..<(visible.location + visible.length)
        guard force || range != lastReportedRange else { return }
        lastReportedRange = range
        dataSource.visibleRangeDidChange(range)
    }

    // MARK: NSTableViewDataSource / Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int { dataSource.rowCount }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let columnIndex = tableView.tableColumns.firstIndex(of: tableColumn),
              let field = fields.first(where: { $0.key == tableColumn.identifier.rawValue }) else { return nil }
        let identifier = Self.reuseIdentifier(for: field.type)
        let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? GridCellView) ?? makeCell(for: field.type, identifier: identifier)
        cell.actions = self
        cell.configure(content(row: row, column: columnIndex))
        cell.isCellFocused = row == table.selectedRow && columnIndex == focusedColumn
        return cell
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("grid.row")
        if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? GridRowView { return reused }
        let rowView = GridRowView(frame: .zero, flattens: flattensRows, drawsAsynchronously: drawsRowsAsynchronously)
        rowView.identifier = identifier
        return rowView
    }

    public func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        let next = GridSort.next(after: sort, clicking: tableColumn.identifier.rawValue)
        sort = next
        updateSortIndicators()
        actions.sortChanged(next)
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updateFocusRing()
        actions.selectionChanged(table.selectedRowIndexes)
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if editing != nil { endEditing(commit: true) }
        return true
    }

    private func content(row: Int, column: Int) -> GridCellContent {
        let field = fieldForColumn(column)
        let rowValue = dataSource.row(at: row)
        return GridCellContent(value: rowValue?.data[field.key], field: field, isPlaceholder: rowValue == nil,
                               isEditable: isEditable && rowValue != nil,
                               presence: rowValue.flatMap { presence[$0.id]?[field.key] })
    }

    // MARK: Presence (other people's cell cursors)

    /// Row ID → field key → a short label (initials) of who is there.
    public private(set) var presence: [String: [String: String]] = [:]

    /// Shows other people's cursors on the cells they're editing; refreshes only affected visible rows.
    public func setPresence(_ markers: [String: [String: String]]) {
        guard markers != presence else { return }
        let changed = Set(markers.keys).union(presence.keys).filter { markers[$0] != presence[$0] }
        presence = markers
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<(visible.location + visible.length) {
            if let id = dataSource.row(at: row)?.id, changed.contains(id) { refreshRow(row) }
        }
    }

    private func fieldForColumn(_ column: Int) -> GridField {
        let key = table.tableColumns[column].identifier.rawValue
        return fields.first { $0.key == key } ?? GridField(key: key, label: key, type: .text)
    }

    static func reuseIdentifier(for type: GridFieldType) -> NSUserInterfaceItemIdentifier {
        switch type {
        case .boolean: NSUserInterfaceItemIdentifier("grid.bool")
        case .select, .priority: NSUserInterfaceItemIdentifier("grid.select")
        case .rating: NSUserInterfaceItemIdentifier("grid.rating")
        case .date: NSUserInterfaceItemIdentifier("grid.date")
        default: NSUserInterfaceItemIdentifier("grid.text")
        }
    }

    private func makeCell(for type: GridFieldType, identifier: NSUserInterfaceItemIdentifier) -> GridCellView {
        let cell: GridCellView = switch type {
        case .boolean: GridCheckboxCellView(frame: .zero)
        case .select, .priority: GridSelectCellView(frame: .zero)
        case .rating: GridRatingCellView(frame: .zero)
        case .date: GridDateCellView(frame: .zero)
        default: GridTextCellView(frame: .zero)
        }
        cell.identifier = identifier
        if let text = cell as? GridTextCellView { text.editorDelegate = self }
        return cell
    }

    private func updateSortIndicators() {
        for column in table.tableColumns {
            let image: NSImage? = sort?.key == column.identifier.rawValue
                ? NSImage(named: sort?.direction == .ascending ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator")
                : nil
            table.setIndicatorImage(image, in: column)
        }
        table.highlightedTableColumn = sort.flatMap { sort in table.tableColumns.first { $0.identifier.rawValue == sort.key } }
    }

    // MARK: Cell cursor

    @objc private func clicked() {
        guard table.clickedColumn >= 0 else { return }
        setFocusedColumn(table.clickedColumn)
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0, table.clickedColumn >= 0 else { return }
        setFocusedColumn(table.clickedColumn)
        gridBeginEditing(initialText: nil)
    }

    private func setFocusedColumn(_ column: Int) {
        focusedColumn = min(max(column, 0), max(table.numberOfColumns - 1, 0))
        updateFocusRing()
        table.scrollColumnToVisible(focusedColumn)
    }

    private var focusedCell: (row: Int, column: Int)?

    private func updateFocusRing() {
        if let old = focusedCell, old.row < table.numberOfRows, old.column < table.numberOfColumns {
            (table.view(atColumn: old.column, row: old.row, makeIfNecessary: false) as? GridCellView)?.isCellFocused = false
        }
        let row = table.selectedRow
        guard row >= 0, focusedColumn < table.numberOfColumns else {
            if focusedCell != nil { actions.focusChanged(nil, nil) }
            focusedCell = nil
            return
        }
        (table.view(atColumn: focusedColumn, row: row, makeIfNecessary: false) as? GridCellView)?.isCellFocused = true
        let moved = focusedCell.map { $0.row != row || $0.column != focusedColumn } ?? true
        focusedCell = (row, focusedColumn)
        if moved { actions.focusChanged(row, fieldForColumn(focusedColumn).key) }
    }

    // MARK: GridTableKeyboardHandler

    func gridMoveFocus(by delta: Int, wrapsRows: Bool) {
        var column = focusedColumn + delta
        var row = table.selectedRow
        if wrapsRows, row >= 0 {
            if column >= table.numberOfColumns, row + 1 < table.numberOfRows { column = 0; row += 1 }
            if column < 0, row > 0 { column = table.numberOfColumns - 1; row -= 1 }
            if row != table.selectedRow { select(row: row) }
        }
        setFocusedColumn(column)
    }

    func gridBeginEditing(initialText: String?) {
        let row = table.selectedRow
        guard isEditable, row >= 0, focusedColumn < table.numberOfColumns else { return }
        table.scrollRowToVisible(row)
        guard let cell = table.view(atColumn: focusedColumn, row: row, makeIfNecessary: true) as? GridCellView else { return }
        if initialText == " ", !(cell is GridCheckboxCellView) { return }
        if cell.beginEditing(initialText: initialText), let text = cell as? GridTextCellView {
            editing = (row, focusedColumn, text)
        }
    }

    func gridMoveSelectedRows(_ direction: GridMoveDirection) {
        let rows = Array(table.selectedRowIndexes)
        guard !rows.isEmpty else { return }
        let target = direction == .up ? (rows.first ?? 0) - 1 : (rows.last ?? 0) + 1
        guard target >= 0, target < table.numberOfRows else { NSSound.beep(); return }
        actions.move(rows, direction)
        // Selection follows the moved rows.
        let shifted = IndexSet(rows.map { direction == .up ? $0 - 1 : $0 + 1 })
        table.selectRowIndexes(shifted, byExtendingSelection: false)
        table.scrollRowToVisible(direction == .up ? shifted.first ?? 0 : shifted.last ?? 0)
    }

    func gridDeleteSelectedRows() {
        let rows = Array(table.selectedRowIndexes)
        guard isEditable, !rows.isEmpty, editing == nil else { NSSound.beep(); return }
        actions.deleteRows(rows)
    }

    func gridCopy() {
        let rows = Array(table.selectedRowIndexes)
        guard !rows.isEmpty else { return }
        // One row: the focused cell (spreadsheet habit). Several rows: whole rows in column order.
        let columns = rows.count == 1 ? [visibleFields[focusedColumn]] : visibleFields
        let text = GridPastePlanner.copyText(rows: rows, fields: columns) { dataSource.row(at: $0) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func gridPaste() {
        guard isEditable, let text = NSPasteboard.general.string(forType: .string) else { return }
        pasteTSV(text)
    }

    /// Plans a paste at the cell cursor (public for tests and the benchmark).
    @discardableResult
    public func pasteTSV(_ text: String) -> GridPastePlan {
        let anchor = max(table.selectedRowIndexes.first ?? 0, 0)
        let plan = GridPastePlanner.plan(cells: TSV.parse(text), anchorRow: anchor, anchorColumn: focusedColumn,
                                         selectedRows: Array(table.selectedRowIndexes), fields: visibleFields,
                                         rowCount: dataSource.rowCount) { dataSource.row(at: $0) }
        actions.paste(plan)
        return plan
    }

    public func select(row: Int, column: Int? = nil) {
        guard row >= 0, row < table.numberOfRows else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        if let column { setFocusedColumn(column) } else { updateFocusRing() }
    }

    // MARK: GridCellActions (checkbox, select, rating, date)

    func cell(_ cell: GridCellView, commit value: JSONValue) {
        let row = table.row(for: cell), column = table.column(for: cell)
        guard row >= 0, column >= 0 else { return }
        actions.commit(row, fieldForColumn(column).key, value)
    }

    // MARK: Text editing (NSTextFieldDelegate)

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let editing, let editor = editing.cell.editor, control === editor else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            endEditing(commit: false)
        case #selector(NSResponder.insertNewline(_:)):
            if endEditing(commit: true) { select(row: min(editing.row + 1, table.numberOfRows - 1)) }
        case #selector(NSResponder.insertTab(_:)):
            if endEditing(commit: true) { gridMoveFocus(by: 1, wrapsRows: true) }
        case #selector(NSResponder.insertBacktab(_:)):
            if endEditing(commit: true) { gridMoveFocus(by: -1, wrapsRows: true) }
        case #selector(NSResponder.moveUp(_:)):
            if endEditing(commit: true) { select(row: max(editing.row - 1, 0)) }
        case #selector(NSResponder.moveDown(_:)):
            if endEditing(commit: true) { select(row: min(editing.row + 1, table.numberOfRows - 1)) }
        default:
            return false
        }
        return true
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        // Focus left the editor (click elsewhere): commit.
        if let editing, let editor = editing.cell.editor, notification.object as AnyObject === editor { endEditing(commit: true) }
    }

    /// Returns false (and keeps editing) when the text doesn't parse for the field's type.
    @discardableResult
    private func endEditing(commit: Bool) -> Bool {
        guard let current = editing else { return true }
        let field = fieldForColumn(current.column)
        if commit {
            switch CellValueCodec.parse(current.cell.editor?.stringValue ?? "", for: field) {
            case .success(let value):
                editing = nil
                current.cell.endEditingUI()
                actions.commit(current.row, field.key, value)
                current.cell.configure(content(row: current.row, column: current.column))
            case .failure(let error):
                NSSound.beep()
                current.cell.editor?.toolTip = error.message
                return false
            }
        } else {
            editing = nil
            current.cell.cancelEditing()
        }
        table.window?.makeFirstResponder(table)
        return true
    }
}
