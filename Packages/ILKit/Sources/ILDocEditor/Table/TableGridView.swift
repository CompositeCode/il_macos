import AppKit
import ILDocModel

/// Lays out a table's cells on its grid (merged cells span their rows and columns), draws static
/// cells and the rules, and handles what belongs to the table rather than one cell: column
/// resizing, cell selection (Shift-click, dragging across cells, Shift-arrows), copy, cut, paste
/// and delete of selected cells, the context menu, and the hover buttons that add a row or column.
@MainActor
final class TableGridView: NSView {
    /// Room below and to the right of the grid for the hover buttons.
    static let gutter: CGFloat = 18
    private static let minimumColumn: CGFloat = 40
    private static let padding: CGFloat = 6

    private unowned let attachment: TableAttachment
    private var addRowButton: NSButton!
    private var addColumnButton: NSButton!
    private var hovering = false { didSet { updateButtons() } }
    /// While a column border is dragged: the column and its live width.
    private var resizing: (column: Int, width: CGFloat)?
    private var cache: (width: CGFloat, columns: [CGFloat], rows: [CGFloat])?
    /// Measured content heights per cell and width (static text measuring is the expensive part).
    private var heights: [TableMap.Cell: (width: CGFloat, height: CGFloat)] = [:]
    private let renderer: LineRenderer

    init(attachment: TableAttachment) {
        self.attachment = attachment
        var renderer = LineRenderer(theme: attachment.host?.theme ?? EditorTheme())
        renderer.tablesAsUnits = false
        self.renderer = renderer
        super.init(frame: .zero)
        addRowButton = makeButton(symbol: "plus", label: "Add Row", identifier: "doc-table-add-row", action: #selector(addRowAtEnd))
        addColumnButton = makeButton(symbol: "plus", label: "Add Column", identifier: "doc-table-add-column", action: #selector(addColumnAtEnd))
        setAccessibilityRole(.table)
        setAccessibilityLabel("Table")
        setAccessibilityIdentifier("doc-table")
        rebuild()
        NotificationCenter.default.addObserver(self, selector: #selector(cellTextChanged(_:)), name: NSText.didChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private func makeButton(symbol: String, label: String, identifier: String, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: self, action: action)
        button.bezelStyle = .inline
        button.isBordered = false
        button.controlSize = .small
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.toolTip = label
        button.isHidden = true
        addSubview(button)
        return button
    }

    // MARK: Cells

    /// Puts the existing cell editors in the view; cells without one are drawn as static text.
    func rebuild() {
        subviews.compactMap { $0 as? DocTextView }.forEach { $0.removeFromSuperview() }
        for r in 0..<attachment.rowCount {
            for c in 0..<attachment.columnCount(row: r) {
                if TableAttachment.eagerCellEditors || !attachment.isStaticCell(row: r, column: c) {
                    _ = attachment.editor(row: r, column: c)
                }
                if let editor = attachment.existingEditor(row: r, column: c) { adopt(editor.textView) }
            }
        }
        cache = nil
        heights = [:]
        needsLayout = true
        needsDisplay = true
    }

    /// Cells whose content changed (the grid didn't): measure and draw only those again.
    func cellsChanged(_ cells: [TableMap.Cell]) {
        guard !cells.isEmpty else { return }
        for cell in cells {
            heights[cell] = nil
            if !attachment.isStaticCell(row: cell.row, column: cell.index), attachment.existingEditor(row: cell.row, column: cell.index) == nil {
                _ = attachment.editor(row: cell.row, column: cell.index)
            }
        }
        let before = cache
        cache = nil
        if let before, metrics(forWidth: before.width).rows == before.rows {
            // Same row heights: redraw just those cells.
            for cell in cells { if let rect = attachment.map.rects[cell] { setNeedsDisplay(frame(of: rect)) } }
        } else {
            needsLayout = true
            needsDisplay = true
        }
    }

    /// A cell editor was made (focus, Find): show it.
    func adopt(_ view: DocTextView) {
        guard view.superview !== self else { return }
        view.textContainerInset = NSSize(width: 2, height: 2)
        view.drawsBackground = false
        view.isVerticallyResizable = false
        addSubview(view, positioned: .below, relativeTo: addRowButton)
        if let cell = view.bridge?.cell { heights[TableMap.Cell(row: cell.row, index: cell.column)] = nil }
        cache = nil
        needsLayout = true
        needsDisplay = true
    }

    @objc private func cellTextChanged(_ note: Notification) {
        guard let view = note.object as? DocTextView, view.superview === self else { return }
        if let cell = view.bridge?.cell { heights[TableMap.Cell(row: cell.row, index: cell.column)] = nil }
        cache = nil
        needsLayout = true
        attachment.invalidateLayout()
    }

    // MARK: Measuring

    private func contentHeight(row: Int, column: Int, width: CGFloat) -> CGFloat {
        let key = TableMap.Cell(row: row, index: column)
        if let known = heights[key], known.width == width { return known.height }
        let height = measureHeight(row: row, column: column, width: width)
        heights[key] = (width, height)
        return height
    }

    private func measureHeight(row: Int, column: Int, width: CGFloat) -> CGFloat {
        if let editor = attachment.existingEditor(row: row, column: column) {
            return editorHeight(editor.textView, width: width)
        }
        let text = staticText(row: row, column: column)
        let inset = 2 * 2 + 2 * 5 as CGFloat // container inset and line fragment padding
        let bounds = text.boundingRect(with: NSSize(width: max(width - inset, 10), height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(ceil(bounds.height) + 4, 22)
    }

    private func editorHeight(_ view: DocTextView, width: CGFloat) -> CGFloat {
        if view.frame.size.width != width { view.frame.size.width = width }
        guard let layout = view.textLayoutManager else { return 22 }
        // Up to the last real paragraph: TextKit 2 adds an empty line fragment after the final "\n".
        var bottom: CGFloat = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                bottom = max(bottom, fragment.layoutFragmentFrame.minY + line.typographicBounds.maxY)
            }
            return true
        }
        return max(ceil(bottom) + view.textContainerInset.height * 2, 22)
    }

    /// The cell's content as the editor would render it, without the final newline.
    private func staticText(row: Int, column: Int) -> NSAttributedString {
        guard let cell = attachment.table[path: [row, column]] else { return NSAttributedString() }
        let out = NSMutableAttributedString()
        for (i, block) in cell.children.enumerated() { out.append(renderer.render(block, topIndex: i).0) }
        if out.length > 0, out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    /// Column widths: `colwidth` where set, the rest share what's left; scaled down to fit.
    private func columnWidths(for total: CGFloat) -> [CGFloat] {
        let map = attachment.map
        guard map.width > 0 else { return [] }
        let available = max(total - Self.gutter - CGFloat(map.width + 1), Self.minimumColumn * CGFloat(map.width))
        var fixed = map.columnWidths(attachment.table)
        if let resizing, resizing.column < fixed.count { fixed[resizing.column] = resizing.width }
        let fixedSum = fixed.compactMap { $0 }.reduce(0, +)
        let free = fixed.filter { $0 == nil }.count
        var widths: [CGFloat]
        if free > 0 {
            let share = max((available - fixedSum) / CGFloat(free), Self.minimumColumn)
            widths = fixed.map { $0 ?? share }
        } else {
            widths = fixed.map { $0 ?? Self.minimumColumn }
        }
        let sum = widths.reduce(0, +)
        if sum > available { widths = widths.map { max($0 * available / sum, Self.minimumColumn / 2) } }
        return widths
    }

    private func metrics(forWidth total: CGFloat) -> (columns: [CGFloat], rows: [CGFloat]) {
        if let cache, cache.width == total { return (cache.columns, cache.rows) }
        let map = attachment.map
        let columns = columnWidths(for: total)
        var rows = Array(repeating: CGFloat(22 + Self.padding * 2), count: map.height)
        // Single-row cells first, then merged cells add what they still need to their last row.
        let rects = map.rects.sorted { ($0.value.height, $0.key.row, $0.key.index) < ($1.value.height, $1.key.row, $1.key.index) }
        for (cell, rect) in rects {
            let width = columns[rect.left..<min(rect.right, columns.count)].reduce(0, +) + CGFloat(rect.width - 1) - Self.padding * 2
            let needed = contentHeight(row: cell.row, column: cell.index, width: width) + Self.padding * 2
            let spanned = rows[rect.top..<rect.bottom].reduce(0, +) + CGFloat(rect.height - 1)
            if needed > spanned { rows[rect.bottom - 1] += needed - spanned }
        }
        cache = (total, columns, rows)
        return (columns, rows)
    }

    func fittingSize(forWidth width: CGFloat) -> CGSize {
        let rows = metrics(forWidth: width).rows
        return CGSize(width: width, height: rows.reduce(0, +) + CGFloat(rows.count + 1) + Self.gutter)
    }

    /// The frame of a grid rectangle (between the rules).
    func frame(of rect: CellRect) -> CGRect {
        let (columns, rows) = metrics(forWidth: bounds.width)
        let x = 1 + columns[..<min(rect.left, columns.count)].reduce(0, +) + CGFloat(rect.left)
        let y = 1 + rows[..<min(rect.top, rows.count)].reduce(0, +) + CGFloat(rect.top)
        let w = columns[min(rect.left, columns.count)..<min(rect.right, columns.count)].reduce(0, +) + CGFloat(rect.width - 1)
        let h = rows[min(rect.top, rows.count)..<min(rect.bottom, rows.count)].reduce(0, +) + CGFloat(rect.height - 1)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var gridSize: CGSize {
        let (columns, rows) = metrics(forWidth: bounds.width)
        return CGSize(width: columns.reduce(0, +) + CGFloat(columns.count + 1), height: rows.reduce(0, +) + CGFloat(rows.count + 1))
    }

    override func layout() {
        super.layout()
        for (cell, rect) in attachment.map.rects {
            guard let editor = attachment.existingEditor(row: cell.row, column: cell.index) else { continue }
            editor.textView.frame = frame(of: rect).insetBy(dx: Self.padding, dy: Self.padding)
        }
        let grid = gridSize
        addRowButton.frame = CGRect(x: 0, y: grid.height + 1, width: grid.width, height: Self.gutter - 2)
        addColumnButton.frame = CGRect(x: grid.width + 1, y: 0, width: Self.gutter - 2, height: grid.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let map = attachment.map
        let grid = gridSize
        for (cell, rect) in map.rects {
            let frame = frame(of: rect)
            guard frame.intersects(dirtyRect) else { continue }
            if attachment.table[path: [cell.row, cell.index]]?.type == "tableHeader" {
                NSColor.quaternaryLabelColor.withAlphaComponent(0.15).setFill()
                frame.fill()
            }
            if attachment.existingEditor(row: cell.row, column: cell.index) == nil {
                let text = staticText(row: cell.row, column: cell.index)
                text.draw(with: frame.insetBy(dx: Self.padding + 2 + 5, dy: Self.padding + 2),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
        if let selected = attachment.selectedRect {
            NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
            frame(of: selected).fill()
        }
        // Rules around every cell (merged cells have no rule inside them).
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: grid.width, height: 1).fill()
        NSRect(x: 0, y: 0, width: 1, height: grid.height).fill()
        for rect in map.rects.values {
            let frame = frame(of: rect)
            NSRect(x: frame.minX - 1, y: frame.maxY, width: frame.width + 2, height: 1).fill()
            NSRect(x: frame.maxX, y: frame.minY - 1, width: 1, height: frame.height + 2).fill()
        }
        if let resizing {
            let x = frame(of: CellRect(top: 0, left: resizing.column, bottom: 1, right: resizing.column + 1)).maxX
            NSColor.controlAccentColor.setFill()
            NSRect(x: x - 1, y: 0, width: 2, height: grid.height).fill()
        }
    }

    // MARK: Hit testing

    /// The cell (row, index in row) under a point.
    func cell(at point: NSPoint) -> TableMap.Cell? {
        attachment.map.rects.first { frame(of: $0.value).insetBy(dx: -0.5, dy: -0.5).contains(point) }?.key
    }

    /// The grid column whose right border is under `point` (resizing).
    private func columnBorder(at point: NSPoint) -> Int? {
        let (columns, _) = metrics(forWidth: bounds.width)
        guard point.y <= gridSize.height else { return nil }
        var x: CGFloat = 1
        for (c, width) in columns.enumerated() {
            x += width
            if abs(point.x - x) <= 3 { return c }
            x += 1
        }
        return nil
    }

    override func resetCursorRects() {
        let (columns, _) = metrics(forWidth: bounds.width)
        var x: CGFloat = 1
        for width in columns {
            x += width
            addCursorRect(NSRect(x: x - 3, y: 0, width: 6, height: gridSize.height), cursor: .resizeLeftRight)
            x += 1
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let column = columnBorder(at: point) { return trackResize(column: column, from: event) }
        guard let cell = cell(at: point) else { return super.mouseDown(with: event) }
        if event.modifierFlags.contains(.shift), let from = attachment.cellSelection?.anchor ?? attachment.lastFocused?.cell.map({ TableMap.Cell(row: $0.row, index: $0.column) }) {
            attachment.selectCells(from: (from.row, from.index), to: (cell.row, cell.index))
            return
        }
        attachment.clearCellSelection()
        // A static cell gets its editor now; the click then places the caret in it.
        guard let editor = attachment.editor(row: cell.row, column: cell.index) else { return }
        layoutSubtreeIfNeeded()
        editor.textView.window?.makeFirstResponder(editor.textView)
        editor.textView.mouseDown(with: event)
    }

    /// Drag on a column's right border: a live guide, then one `colwidth` write on release.
    private func trackResize(column: Int, from event: NSEvent) {
        guard let window else { return }
        let start = convert(event.locationInWindow, from: nil).x
        let initial = metrics(forWidth: bounds.width).columns[column]
        resizing = (column, initial)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let x = convert(next.locationInWindow, from: nil).x
            resizing = (column, max(initial + x - start, Self.minimumColumn))
            cache = nil
            needsLayout = true
            needsDisplay = true
            if next.type == .leftMouseUp { break }
        }
        let width = resizing.map { Int($0.width.rounded()) }
        resizing = nil
        cache = nil
        attachment.setColumnWidth(column, to: width)
    }

    /// Dragging from inside a cell editor: within the cell it selects text, across cells it makes
    /// a cell selection. Called by the cell's `DocTextView`.
    func trackSelection(from editor: DocumentModelBridge, event: NSEvent) {
        guard let window, let origin = editor.cell else { return }
        let view = editor.textView
        let anchor = view.characterIndexForInsertion(at: view.convert(event.locationInWindow, from: nil))
        window.makeFirstResponder(view)
        editor.select(NSRange(location: min(anchor, max(editor.storage.length - 1, 0)), length: 0))
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let point = convert(next.locationInWindow, from: nil)
            if let cell = cell(at: point), cell != TableMap.Cell(row: origin.row, index: origin.column) {
                attachment.selectCells(from: (origin.row, origin.column), to: (cell.row, cell.index))
            } else {
                if attachment.cellSelection != nil {
                    attachment.clearCellSelection()
                    window.makeFirstResponder(view)
                }
                let index = view.characterIndexForInsertion(at: view.convert(next.locationInWindow, from: nil))
                let limit = max(editor.storage.length - 1, 0)
                let a = min(anchor, limit), b = min(index, limit)
                editor.select(NSRange(location: min(a, b), length: abs(b - a)))
            }
            autoscroll(with: next)
        }
    }

    // MARK: Hover buttons

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    private func updateButtons() {
        let editable = attachment.host?.document.isReadOnly == false
        addRowButton.isHidden = !(hovering && editable)
        addColumnButton.isHidden = !(hovering && editable)
    }

    @objc func addRowAtEnd() { attachment.insertRow(at: attachment.map.height) }
    @objc func addColumnAtEnd() { attachment.insertColumn(at: attachment.map.width) }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let cell = cell(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return TableMenu.make(for: attachment, row: cell.row, column: cell.index)
    }

    // MARK: Keyboard (while cells are selected)

    override var acceptsFirstResponder: Bool { attachment.cellSelection != nil }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

    override func deleteBackward(_ sender: Any?) { attachment.clearSelectedCells() }
    override func deleteForward(_ sender: Any?) { attachment.clearSelectedCells() }
    override func cancelOperation(_ sender: Any?) { attachment.clearCellSelection(focusAnchor: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { attachment.extendCellSelection(.up) }
    override func moveDownAndModifySelection(_ sender: Any?) { attachment.extendCellSelection(.down) }
    override func moveLeftAndModifySelection(_ sender: Any?) { attachment.extendCellSelection(.left) }
    override func moveRightAndModifySelection(_ sender: Any?) { attachment.extendCellSelection(.right) }
    override func moveUp(_ sender: Any?) { attachment.clearCellSelection(focusAnchor: true) }
    override func moveDown(_ sender: Any?) { attachment.clearCellSelection(focusAnchor: true) }
    override func moveLeft(_ sender: Any?) { attachment.clearCellSelection(focusAnchor: true) }
    override func moveRight(_ sender: Any?) { attachment.clearCellSelection(focusAnchor: true) }
    override func selectAll(_ sender: Any?) { attachment.selectAllCells() }
    override func insertText(_ insertString: Any) {}

    @objc func copy(_ sender: Any?) { attachment.copySelectedCells(to: .general) }
    @objc func cut(_ sender: Any?) {
        guard attachment.host?.document.isReadOnly == false, attachment.copySelectedCells(to: .general) else { return }
        attachment.clearSelectedCells()
    }
    @objc func paste(_ sender: Any?) { attachment.pasteCells(from: .general) }
    @objc func undo(_ sender: Any?) { attachment.host?.undo() }
    @objc func redo(_ sender: Any?) { attachment.host?.redo() }

    // MARK: Accessibility

    override func accessibilityRowCount() -> Int { attachment.map.height }
    override func accessibilityColumnCount() -> Int { attachment.map.width }
}

/// The table's context menu (cells and the grid): rows, columns, header row and column, merging.
@MainActor
enum TableMenu {
    static func make(for table: TableAttachment, row: Int, column: Int) -> NSMenu {
        let menu = NSMenu(title: "Table")
        let target = TableMenuTarget(table: table, row: row, column: column)
        let rect = table.rect(row: row, column: column) ?? CellRect(top: row, left: column, bottom: row + 1, right: column + 1)
        func add(_ title: String, _ id: String, enabled: Bool = true, state: Bool = false, _ action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(TableMenuTarget.run(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = TableMenuTarget.Action(action)
            item.isEnabled = enabled
            item.state = state ? .on : .off
            item.identifier = NSUserInterfaceItemIdentifier("doc-table-\(id)")
            menu.addItem(item)
        }
        let editable = table.host?.document.isReadOnly == false
        add("Insert Row Above", "row-above", enabled: editable) { table.insertRow(at: rect.top) }
        add("Insert Row Below", "row-below", enabled: editable) { table.insertRow(at: rect.bottom) }
        add("Insert Column Left", "column-left", enabled: editable) { table.insertColumn(at: rect.left) }
        add("Insert Column Right", "column-right", enabled: editable) { table.insertColumn(at: rect.right) }
        menu.addItem(.separator())
        add("Delete Row", "delete-row", enabled: editable && table.map.height > 1) { table.removeRow(at: rect.top) }
        add("Delete Column", "delete-column", enabled: editable && table.map.width > 1) { table.removeColumn(at: rect.left) }
        menu.addItem(.separator())
        add("Merge Cells", "merge", enabled: editable && table.selectedCells.count > 1) { table.mergeSelectedCells() }
        add("Split Cell", "split", enabled: editable && (rect.width > 1 || rect.height > 1)) { table.splitCell(row: row, column: column) }
        add("Header Row", "header-row", enabled: editable, state: Tables.hasHeaderRow(table.table)) { table.toggleHeaderRow() }
        add("Header Column", "header-column", enabled: editable, state: Tables.hasHeaderColumn(table.table)) { table.toggleHeaderColumn() }
        add("Reset Column Width", "reset-width", enabled: editable && table.map.columnWidths(table.table)[safe: rect.left] != nil) {
            table.setColumnWidth(rect.left, to: nil)
        }
        menu.addItem(.separator())
        add("Delete Table", "delete", enabled: editable) { table.deleteTable() }
        // The menu holds its target for as long as it's shown.
        objc_setAssociatedObject(menu, &TableMenuTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
        return menu
    }
}

@MainActor
final class TableMenuTarget: NSObject {
    nonisolated(unsafe) static var key = 0
    final class Action: NSObject {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
    }
    weak var table: TableAttachment?
    let row: Int, column: Int
    init(table: TableAttachment, row: Int, column: Int) { self.table = table; self.row = row; self.column = column }
    @objc func run(_ item: NSMenuItem) { (item.representedObject as? Action)?.body() }
}
