import AppKit
import ILDocModel
import OSLog

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor.Table")

/// A table in the main editor: one U+FFFC line whose attachment view is a grid of cell editors.
/// TextKit 2 has no `NSTextTable`, so each cell is its own `DocTextView` with its own
/// `DocumentModelBridge` scoped to the cell's path (`table/row/cell`), bound to the same Yjs
/// document. Cell text therefore gets every editing rule the main editor has (marks, lists,
/// IME, undo), and concurrent edits merge per character.
@MainActor
final class TableAttachment: ViewAttachment {
    weak var host: DocumentModelBridge?
    /// Path of the table relative to the host's scope (kept current by `AttachmentStore.reindex`).
    var path: [Int] = []
    private(set) var table: PMNode
    private var editors: [[DocumentModelBridge?]] = []
    private weak var gridView: TableGridView?

    override init(node: PMNode) {
        table = node
        super.init(node: node)
        editors = node.children.map { Array(repeating: nil, count: $0.children.count) }
    }

    var rowCount: Int { table.children.count }
    func columnCount(row: Int) -> Int { table.children.indices.contains(row) ? table.children[row].children.count : 0 }

    /// Absolute path of a cell, or nil once it no longer exists.
    func cellPath(row: Int, column: Int) -> [Int]? {
        guard let host, let scope = host.scope, row < rowCount, column < columnCount(row: row) else { return nil }
        return scope + path + [row, column]
    }

    /// The editor of one cell (created on first use, so remote updates and tests work without a window).
    func editor(row: Int, column: Int) -> DocumentModelBridge? {
        guard let host, row < rowCount, column < columnCount(row: row) else { return nil }
        if let existing = editors[row][column] { return existing }
        do {
            let bridge = try DocumentModelBridge(document: host.document, scope: { [weak self] in self?.cellPath(row: row, column: column) },
                                                 isCellEditor: true)
            bridge.cell = .init(self, row, column)
            editors[row][column] = bridge
            return bridge
        } catch {
            logger.error("Cell editor failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The table changed in the model (a remote update, a structure command). Editors of cells that
    /// still exist are kept, so focus and selection survive; their content refreshes itself.
    func update(table newTable: PMNode) {
        let shapeChanged = newTable.children.map(\.children.count) != table.children.map(\.children.count)
        table = newTable
        if shapeChanged {
            editors = newTable.children.enumerated().map { r, row in
                (0..<row.children.count).map { c in r < editors.count && c < editors[r].count ? editors[r][c] : nil }
            }
            // Re-read kept editors: their path may now point at different content.
            for row in editors { for editor in row { try? editor?.reload() } }
        }
        gridView?.rebuild()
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
        return CGSize(width: width, height: CGFloat(max(rowCount, 1)) * 30)
    }

    // MARK: Structure commands (prosemirror-tables)

    @discardableResult func insertRow(at index: Int) -> Bool {
        host?.runTableCommand(at: path) { Tables.insertRow(&$0, at: index); return true } ?? false
    }
    @discardableResult func removeRow(at index: Int) -> Bool {
        host?.runTableCommand(at: path) { Tables.removeRow(&$0, at: index) } ?? false
    }
    @discardableResult func insertColumn(at index: Int) -> Bool {
        host?.runTableCommand(at: path) { Tables.insertColumn(&$0, at: index); return true } ?? false
    }
    @discardableResult func removeColumn(at index: Int) -> Bool {
        host?.runTableCommand(at: path) { Tables.removeColumn(&$0, at: index) } ?? false
    }

    /// Tab / Shift-Tab in a cell (`goToNextCell`); Tab in the last cell adds a row, as on the web.
    func focusCell(after row: Int, _ column: Int, forward: Bool) {
        var r = row, c = column + (forward ? 1 : -1)
        if c >= columnCount(row: r) { r += 1; c = 0 }
        if c < 0 { r -= 1; c = max(columnCount(row: r) - 1, 0) }
        if r >= rowCount, forward {
            insertRow(at: rowCount)
            r = rowCount - 1; c = 0
        }
        guard r >= 0, let editor = editor(row: r, column: c) else { return }
        editor.textView.window?.makeFirstResponder(editor.textView)
        editor.select(NSRange(location: 0, length: 0))
    }
}

/// Lays out the cell editors in a grid and draws the rules. Columns share the width equally
/// (`colwidth` is kept in the model but not applied in the prototype).
@MainActor
final class TableGridView: NSView {
    private unowned let attachment: TableAttachment
    private var cellViews: [[DocTextView]] = []
    private let padding: CGFloat = 6

    init(attachment: TableAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
        rebuild()
        NotificationCenter.default.addObserver(self, selector: #selector(cellTextChanged(_:)), name: NSText.didChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func rebuild() {
        cellViews.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        cellViews = (0..<attachment.rowCount).map { r in
            (0..<attachment.columnCount(row: r)).compactMap { c in attachment.editor(row: r, column: c)?.textView }
        }
        for view in cellViews.flatMap({ $0 }) {
            view.textContainerInset = NSSize(width: 2, height: 2)
            view.drawsBackground = false
            view.isVerticallyResizable = false
            addSubview(view)
        }
        needsLayout = true
        needsDisplay = true
    }

    @objc private func cellTextChanged(_ note: Notification) {
        guard let view = note.object as? DocTextView, cellViews.contains(where: { $0.contains(view) }) else { return }
        needsLayout = true
        attachment.invalidateLayout()
    }

    private func height(of view: DocTextView, width: CGFloat) -> CGFloat {
        view.frame.size.width = width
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

    private func rowHeights(width: CGFloat) -> [CGFloat] {
        let columns = max(cellViews.map(\.count).max() ?? 1, 1)
        let cellWidth = (width - CGFloat(columns + 1)) / CGFloat(columns) - padding * 2
        return cellViews.map { row in (row.map { height(of: $0, width: cellWidth) }.max() ?? 22) + padding * 2 }
    }

    func fittingSize(forWidth width: CGFloat) -> CGSize {
        CGSize(width: width, height: rowHeights(width: width).reduce(0, +) + CGFloat(cellViews.count + 1))
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let columns = max(cellViews.map(\.count).max() ?? 1, 1)
        let columnWidth = (width - CGFloat(columns + 1)) / CGFloat(columns)
        var y: CGFloat = 1
        for (r, row) in cellViews.enumerated() {
            let h = rowHeights(width: width)[safe: r] ?? 30
            for (c, view) in row.enumerated() {
                view.frame = CGRect(x: 1 + CGFloat(c) * (columnWidth + 1) + padding, y: y + padding,
                                    width: columnWidth - padding * 2, height: h - padding * 2)
            }
            y += h + 1
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setStroke()
        NSColor.separatorColor.setFill()
        let columns = max(cellViews.map(\.count).max() ?? 1, 1)
        let columnWidth = (bounds.width - CGFloat(columns + 1)) / CGFloat(columns)
        let heights = rowHeights(width: bounds.width)
        if attachment.table.children.first?.children.allSatisfy({ $0.type == "tableHeader" }) == true, let first = heights.first {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.15).setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: first + 1).fill()
            NSColor.separatorColor.setFill()
        }
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        var y: CGFloat = 1
        for h in heights { y += h; NSRect(x: 0, y: y, width: bounds.width, height: 1).fill(); y += 1 }
        for c in 0...columns { NSRect(x: CGFloat(c) * (columnWidth + 1), y: 0, width: 1, height: y).fill() }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension DocumentModelBridge {
    /// Buffer location of a top-level block.
    func offset(forTopBlock index: Int) -> Int? { blocks.indices.contains(index) ? blocks[index].location : nil }
}
