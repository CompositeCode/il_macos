import AppKit
import ILCore

/// Intents the grid forwards to its owner. The grid never writes data itself. Row indexes are data-source
/// indexes (group header rows never reach the owner).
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
    /// What a dragged row puts on the pasteboard (Send to… by dragging rows); `nil` = rows can't be dragged.
    public var dragItem: (@MainActor (_ rowIndex: Int) -> (any NSPasteboardWriting)?)?

    public init(commit: @escaping @MainActor (Int, String, JSONValue) -> Void = { _, _, _ in },
                move: @escaping @MainActor ([Int], GridMoveDirection) -> Void = { _, _ in },
                paste: @escaping @MainActor (GridPastePlan) -> Void = { _ in },
                sortChanged: @escaping @MainActor (GridSort?) -> Void = { _ in },
                selectionChanged: @escaping @MainActor (IndexSet) -> Void = { _ in },
                deleteRows: @escaping @MainActor ([Int]) -> Void = { _ in },
                focusChanged: @escaping @MainActor (Int?, String?) -> Void = { _, _ in },
                dragItem: (@MainActor (Int) -> (any NSPasteboardWriting)?)? = nil) {
        self.commit = commit
        self.move = move
        self.paste = paste
        self.sortChanged = sortChanged
        self.selectionChanged = selectionChanged
        self.deleteRows = deleteRows
        self.focusChanged = focusChanged
        self.dragItem = dragItem
    }
}

/// A request to edit a cell with an editor the grid doesn't have (person and row pickers). The owner shows
/// its editor anchored on `anchor` and calls `commit` with the new value (or doesn't, to cancel).
public struct GridCustomEditRequest {
    public let field: GridField
    public let value: JSONValue?
    /// Data-source index of the row.
    public let rowIndex: Int
    public let anchor: NSView
    public let commit: @MainActor (JSONValue) -> Void
}

/// Owns the scroll view and table, and is their data source and delegate. Bridges the windowed
/// `GridDataSource` to `NSTableView`: reports the visible range as the clip view scrolls, refreshes
/// only visible cells when pages land, and runs the cell cursor and inline editors.
///
/// When grouped, table rows are group headers and data rows (`GridGroupLayout`); everything handed to the
/// data source and to `actions` is in data-source indexes.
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
    /// Text to show for a value instead of the default formatting (names for person and link-to-row IDs).
    /// Return `nil` to use the default. Call `refreshVisibleRows()` when names arrive.
    public var displayText: (@MainActor (GridField, JSONValue) -> String?)?
    /// Editors for field types the grid doesn't edit itself. Return true when the owner took the edit.
    public var customEditor: (@MainActor (GridCustomEditRequest) -> Bool)?

    public static let rowHeight: CGFloat = 24
    private var editing: (row: Int, column: Int, cell: GridTextCellView)?
    private var lastReportedRange: Range<Int> = 0..<0

    // Grouping
    public private(set) var grouping: GridGrouping?
    public private(set) var layout: GridGroupLayout?
    /// Group key of every data row seen since the last reset (`nil` = not loaded yet). Kept when pages are
    /// evicted, so a group's header doesn't come back when its first page scrolls out and in again.
    private var groupKeys: [String?] = []
    /// A representative value per group key (for the header's label).
    private var groupSamples: [String: JSONValue] = [:]
    public private(set) var collapsedGroups: Set<String> = []
    private var layoutNeedsRebuild = false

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
        table.floatsGroupRows = true
        // Vertical drags extend the selection (spreadsheet habit); sideways drags pick rows up (Send to…).
        table.verticalMotionCanBeginDrag = false
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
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

    /// Groups rows by a field (the data source must sort by it), or ungroups with `nil`.
    public func setGrouping(_ newGrouping: GridGrouping?) {
        guard newGrouping != grouping else { return }
        let keyChanged = newGrouping?.field.key != grouping?.field.key
        grouping = newGrouping
        if keyChanged {
            collapsedGroups = []
            groupSamples = [:]
            groupKeys = []
            learnGroupKeys(in: IndexSet(integersIn: 0..<dataSource.rowCount))
        }
        rebuildLayout(force: true)
    }

    /// Collapses or expands a group by its key.
    public func toggleGroup(_ key: String) {
        if collapsedGroups.contains(key) { collapsedGroups.remove(key) } else { collapsedGroups.insert(key) }
        rebuildLayout(force: true)
    }

    /// The header label for a group key.
    public func groupLabel(for key: String) -> String {
        guard let grouping else { return key }
        guard !key.isEmpty, let sample = groupSamples[key] else { return "No \(grouping.field.label)" }
        let text = displayText?(grouping.field, sample) ?? CellValueCodec.display(sample, for: grouping.field)
        return text.isEmpty ? "No \(grouping.field.label)" : text
    }

    private func attach(_ source: any GridDataSource) {
        source.changeHandler = { [weak self] change in self?.handle(change) }
        groupKeys = []
        groupSamples = [:]
        if grouping != nil {
            learnGroupKeys(in: IndexSet(integersIn: 0..<source.rowCount))
            layout = makeLayout()
        }
        table.reloadData()
        reportVisibleRange(force: true)
    }

    /// Fields in on-screen column order (columns can be reordered by dragging headers).
    var visibleFields: [GridField] {
        table.tableColumns.compactMap { column in fields.first { $0.key == column.identifier.rawValue } }
    }

    /// Re-renders the visible cells (after names for IDs arrive, for example).
    public func refreshVisibleRows() {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<(visible.location + visible.length) { refreshRow(row) }
    }

    // MARK: Display ↔ data rows

    /// Table rows: data rows plus group headers.
    var displayCount: Int { layout?.count ?? dataSource.rowCount }

    /// Data-source index of a table row; `nil` for a group header.
    public func dataIndex(forDisplayRow row: Int) -> Int? {
        guard let layout else { return row >= 0 && row < dataSource.rowCount ? row : nil }
        return layout.dataIndex(atDisplay: row)
    }

    /// Table row of a data row; `nil` when it's hidden in a collapsed group.
    public func displayRow(forDataIndex index: Int) -> Int? {
        guard let layout else { return index }
        return layout.displayIndex(ofData: index)
    }

    private func dataIndexes(_ displayRows: IndexSet) -> [Int] {
        displayRows.compactMap(dataIndex(forDisplayRow:))
    }

    private func isHeaderRow(_ row: Int) -> Bool { layout?.isHeader(row) ?? false }

    /// The next selectable (non-header) row from `row` in a direction, or `nil`.
    func nextSelectableRow(from row: Int, by delta: Int) -> Int? {
        var candidate = row + delta
        while candidate >= 0, candidate < displayCount {
            if !isHeaderRow(candidate) { return candidate }
            candidate += delta > 0 ? 1 : -1
        }
        return nil
    }

    // MARK: Grouping layout

    private func learnGroupKeys(in indexes: IndexSet) {
        guard let grouping else { return }
        let count = dataSource.rowCount
        if groupKeys.count != count {
            if groupKeys.count < count { groupKeys += Array(repeating: nil, count: count - groupKeys.count) } else { groupKeys.removeLast(groupKeys.count - count) }
        }
        for index in indexes where index < count {
            guard let row = dataSource.row(at: index) else { continue }
            let key = grouping.key(of: row)
            groupKeys[index] = key
            if groupSamples[key] == nil, let value = row.data[grouping.field.key] { groupSamples[key] = value }
        }
    }

    private func makeLayout() -> GridGroupLayout? {
        guard grouping != nil else { return nil }
        return GridGroupLayout(keys: groupKeys, isCountExact: dataSource.isCountExact, collapsed: collapsedGroups)
    }

    /// Rebuilds the layout from the known keys; applies it now, or after the inline editor closes.
    private func rebuildLayout(force: Bool = false) {
        guard editing == nil else { layoutNeedsRebuild = true; return }
        layoutNeedsRebuild = false
        let new = makeLayout()
        guard force || new != layout else { return }
        apply(new)
    }

    /// Swaps in a new layout, keeping the selection (by data row) and the scroll position steady.
    private func apply(_ new: GridGroupLayout?) {
        let old = layout
        let selected = dataIndexes(table.selectedRowIndexes)
        // Anchor: the first visible table row and how far it's scrolled past the top.
        let clip = scrollView.contentView
        let top = table.row(at: NSPoint(x: 0, y: clip.bounds.minY))
        var anchor: (item: GridDisplayItem, offset: CGFloat)?
        if top > 0 {
            let item: GridDisplayItem? = old.map { $0.item(at: top) } ?? .row(top)
            if let item { anchor = (item, clip.bounds.minY - table.rect(ofRow: top).minY) }
        }
        layout = new
        table.reloadData()
        let restored = IndexSet(selected.compactMap(displayRow(forDataIndex:)))
        if restored != table.selectedRowIndexes { table.selectRowIndexes(restored, byExtendingSelection: false) }
        if let anchor {
            let row: Int? = switch anchor.item {
            case .header(let header): new?.displayIndex(ofHeader: header.key) ?? header.dataIndex
            case .row(let index): displayRow(forDataIndex: index) ?? new?.headers.last(where: { $0.dataIndex <= index }).flatMap { new?.displayIndex(ofHeader: $0.key) }
            }
            if let row, row < table.numberOfRows {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(table.rect(ofRow: row).minY + anchor.offset, 0)))
                scrollView.reflectScrolledClipView(clip)
            }
        }
        reportVisibleRange(force: true)
    }

    // MARK: Data source changes

    private func handle(_ change: GridDataSourceChange) {
        switch change {
        case .count:
            if grouping != nil {
                learnGroupKeys(in: [])
                let new = makeLayout()
                if editing == nil, let new, let old = layout, new.extendsTail(of: old) {
                    layout = new
                    table.noteNumberOfRowsChanged()
                } else {
                    rebuildLayout()
                }
            } else {
                table.noteNumberOfRowsChanged()
            }
            reportVisibleRange(force: true)
        case .reset:
            endEditing(commit: false)
            groupKeys = []
            if grouping != nil { learnGroupKeys(in: []) }
            layout = makeLayout()
            table.reloadData()
            reportVisibleRange(force: true)
        case .rows(let indexes):
            if grouping != nil {
                learnGroupKeys(in: indexes)
                let new = makeLayout()
                if new != layout {
                    if editing == nil { apply(new) } else { layoutNeedsRebuild = true }
                    if editing == nil { return }
                }
            }
            // Reconfigure the visible cells in place; no view churn, no reloadData.
            let visible = table.rows(in: table.visibleRect)
            guard visible.length > 0 else { return }
            for row in visible.location..<(visible.location + visible.length) {
                guard let data = dataIndex(forDisplayRow: row), indexes.contains(data) else { continue }
                refreshRow(row)
            }
        }
    }

    private func refreshRow(_ row: Int) {
        if isHeaderRow(row) {
            if case .header(let header)? = layout?.item(at: row),
               let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? GridGroupHeaderView {
                view.configure(header, label: groupLabel(for: header.key))
            }
            return
        }
        for columnIndex in 0..<table.numberOfColumns {
            if let editing, editing.row == row, editing.column == columnIndex { continue }
            guard let cell = table.view(atColumn: columnIndex, row: row, makeIfNecessary: false) as? GridCellView else { continue }
            cell.configure(content(row: row, column: columnIndex))
        }
    }

    @objc private func clipViewBoundsChanged(_ notification: Notification) { reportVisibleRange(force: false) }

    func reportVisibleRange(force: Bool) {
        let visible = table.rows(in: table.visibleRect)
        let display = visible.location..<(visible.location + visible.length)
        let range = layout?.dataRange(forDisplay: display) ?? display
        guard force || range != lastReportedRange else { return }
        lastReportedRange = range
        dataSource.visibleRangeDidChange(range)
    }

    // MARK: NSTableViewDataSource / Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int { displayCount }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { isHeaderRow(row) }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .header(let header)? = layout?.item(at: row) {
            let view = (tableView.makeView(withIdentifier: GridGroupHeaderView.identifier, owner: nil) as? GridGroupHeaderView) ?? GridGroupHeaderView(frame: .zero)
            view.onToggle = { [weak self] key in self?.toggleGroup(key) }
            view.configure(header, label: groupLabel(for: header.key))
            return view
        }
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
        actions.selectionChanged(IndexSet(dataIndexes(table.selectedRowIndexes)))
    }

    public func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        if editing != nil { endEditing(commit: true) }
        guard layout != nil else { return proposed }
        return proposed.filteredIndexSet { !isHeaderRow($0) }
    }

    // MARK: Dragging rows out (Send to…)

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard editing == nil, let dragItem = actions.dragItem, let index = dataIndex(forDisplayRow: row),
              dataSource.row(at: index) != nil else { return nil }
        return dragItem(index)
    }

    // MARK: Cells

    private func content(row: Int, column: Int) -> GridCellContent {
        let field = fieldForColumn(column)
        let rowValue = dataIndex(forDisplayRow: row).flatMap { dataSource.row(at: $0) }
        let value = rowValue?.data[field.key]
        return GridCellContent(value: value, field: field, isPlaceholder: rowValue == nil,
                               isEditable: isEditable && rowValue != nil,
                               presence: rowValue.flatMap { presence[$0.id]?[field.key] },
                               displayText: value.flatMap { value in displayText?(field, value) })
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
            if let index = dataIndex(forDisplayRow: row), let id = dataSource.row(at: index)?.id, changed.contains(id) { refreshRow(row) }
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
        if table.clickedRow >= 0, case .header(let header)? = layout?.item(at: table.clickedRow) {
            toggleGroup(header.key)
            return
        }
        guard table.clickedColumn >= 0 else { return }
        setFocusedColumn(table.clickedColumn)
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0, table.clickedColumn >= 0, !isHeaderRow(table.clickedRow) else { return }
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
        guard row >= 0, focusedColumn < table.numberOfColumns, !isHeaderRow(row) else {
            if focusedCell != nil { actions.focusChanged(nil, nil) }
            focusedCell = nil
            return
        }
        (table.view(atColumn: focusedColumn, row: row, makeIfNecessary: false) as? GridCellView)?.isCellFocused = true
        let moved = focusedCell.map { $0.row != row || $0.column != focusedColumn } ?? true
        focusedCell = (row, focusedColumn)
        if moved { actions.focusChanged(dataIndex(forDisplayRow: row), fieldForColumn(focusedColumn).key) }
    }

    // MARK: GridTableKeyboardHandler

    func gridMoveFocus(by delta: Int, wrapsRows: Bool) {
        var column = focusedColumn + delta
        var row = table.selectedRow
        if wrapsRows, row >= 0 {
            if column >= table.numberOfColumns, let next = nextSelectableRow(from: row, by: 1) { column = 0; row = next }
            if column < 0, let previous = nextSelectableRow(from: row, by: -1) { column = table.numberOfColumns - 1; row = previous }
            if row != table.selectedRow { selectDisplay(row: row) }
        }
        setFocusedColumn(column)
    }

    /// ↑/↓ when grouped: skip header rows. Returns false to let the table handle the key (not grouped).
    func gridMoveRowSelection(by delta: Int, extending: Bool) -> Bool {
        guard layout != nil else { return false }
        let selected = table.selectedRowIndexes
        let lead = selected.isEmpty ? (delta > 0 ? -1 : displayCount) : (delta > 0 ? selected.last ?? 0 : selected.first ?? 0)
        guard let next = nextSelectableRow(from: lead, by: delta) else { NSSound.beep(); return true }
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: extending)
        table.scrollRowToVisible(next)
        return true
    }

    func gridBeginEditing(initialText: String?) {
        let row = table.selectedRow
        guard isEditable, row >= 0, focusedColumn < table.numberOfColumns, let dataRow = dataIndex(forDisplayRow: row) else { return }
        table.scrollRowToVisible(row)
        guard let cell = table.view(atColumn: focusedColumn, row: row, makeIfNecessary: true) as? GridCellView else { return }
        let field = fieldForColumn(focusedColumn)
        if let customEditor, let rowValue = dataSource.row(at: dataRow), initialText != " " {
            let request = GridCustomEditRequest(field: field, value: rowValue.data[field.key], rowIndex: dataRow, anchor: cell) { [weak self] value in
                self?.actions.commit(dataRow, field.key, value)
            }
            if customEditor(request) { return }
        }
        if initialText == " ", !(cell is GridCheckboxCellView) { return }
        if cell.beginEditing(initialText: initialText), let text = cell as? GridTextCellView {
            editing = (row, focusedColumn, text)
        }
    }

    func gridMoveSelectedRows(_ direction: GridMoveDirection) {
        let rows = Array(table.selectedRowIndexes)
        guard !rows.isEmpty else { return }
        // Grouped tables are sorted by the group field, so manual order doesn't apply.
        guard layout == nil else { NSSound.beep(); return }
        let target = direction == .up ? (rows.first ?? 0) - 1 : (rows.last ?? 0) + 1
        guard target >= 0, target < table.numberOfRows else { NSSound.beep(); return }
        actions.move(rows, direction)
        // Selection follows the moved rows.
        let shifted = IndexSet(rows.map { direction == .up ? $0 - 1 : $0 + 1 })
        table.selectRowIndexes(shifted, byExtendingSelection: false)
        table.scrollRowToVisible(direction == .up ? shifted.first ?? 0 : shifted.last ?? 0)
    }

    func gridDeleteSelectedRows() {
        let rows = dataIndexes(table.selectedRowIndexes)
        guard isEditable, !rows.isEmpty, editing == nil else { NSSound.beep(); return }
        actions.deleteRows(rows)
    }

    func gridCopy() {
        let rows = dataIndexes(table.selectedRowIndexes)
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
        let selected = dataIndexes(table.selectedRowIndexes)
        let anchor = max(selected.first ?? 0, 0)
        let plan = GridPastePlanner.plan(cells: TSV.parse(text), anchorRow: anchor, anchorColumn: focusedColumn,
                                         selectedRows: selected, fields: visibleFields,
                                         rowCount: dataSource.rowCount) { dataSource.row(at: $0) }
        actions.paste(plan)
        return plan
    }

    /// Selects a data row (and optionally a column) and scrolls to it; a row in a collapsed group expands it.
    public func select(row: Int, column: Int? = nil) {
        guard row >= 0, row < dataSource.rowCount else { return }
        if displayRow(forDataIndex: row) == nil, let layout,
           let header = layout.headers.last(where: { $0.dataIndex <= row && $0.isCollapsed }) {
            toggleGroup(header.key)
        }
        guard let display = displayRow(forDataIndex: row) else { return }
        selectDisplay(row: display, column: column)
    }

    private func selectDisplay(row: Int, column: Int? = nil) {
        guard row >= 0, row < table.numberOfRows, !isHeaderRow(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        if let column { setFocusedColumn(column) } else { updateFocusRing() }
    }

    // MARK: GridCellActions (checkbox, select, rating, date)

    func cell(_ cell: GridCellView, commit value: JSONValue) {
        let row = table.row(for: cell), column = table.column(for: cell)
        guard row >= 0, column >= 0, let dataRow = dataIndex(forDisplayRow: row) else { return }
        actions.commit(dataRow, fieldForColumn(column).key, value)
    }

    // MARK: Text editing (NSTextFieldDelegate)

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let editing, let editor = editing.cell.editor, control === editor else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            endEditing(commit: false)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            if endEditing(commit: true) { selectDisplay(row: nextSelectableRow(from: editing.row, by: 1) ?? editing.row) }
        case #selector(NSResponder.insertTab(_:)):
            if endEditing(commit: true) { gridMoveFocus(by: 1, wrapsRows: true) }
        case #selector(NSResponder.insertBacktab(_:)):
            if endEditing(commit: true) { gridMoveFocus(by: -1, wrapsRows: true) }
        case #selector(NSResponder.moveUp(_:)):
            if endEditing(commit: true) { selectDisplay(row: nextSelectableRow(from: editing.row, by: -1) ?? editing.row) }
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
                if let dataRow = dataIndex(forDisplayRow: current.row) { actions.commit(dataRow, field.key, value) }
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
        if layoutNeedsRebuild {
            // After the caller has moved the selection (it works in the current layout).
            Task { @MainActor [weak self] in self?.rebuildLayout() }
        }
        return true
    }
}
