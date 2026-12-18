import AppKit
import ILDocModel

/// Arrow keys into, around and out of tables (prosemirror-tables' arrow handling): from the
/// line above or below a table the caret enters its first or last row; at a cell's edge it moves
/// to the neighbouring cell; past the table's edge it returns to the main editor.
enum ArrowDirection { case up, down, left, right }

extension TableAttachment {
    /// Puts the caret in a cell (at its start or end) and focuses its editor.
    @discardableResult
    func focus(row: Int, column: Int, atEnd: Bool) -> DocumentModelBridge? {
        guard let editor = editor(row: row, column: min(column, max(columnCount(row: row) - 1, 0))) else { return nil }
        editor.textView.window?.makeFirstResponder(editor.textView)
        let end = max(editor.storage.length - 1, 0)
        editor.select(NSRange(location: atEnd ? end : 0, length: 0))
        lastFocused = editor
        return editor
    }

    /// Leaves the table from a cell at its edge.
    func exit(from row: Int, _ column: Int, _ direction: ArrowDirection) {
        switch direction {
        case .up where row > 0: focus(row: row - 1, column: column, atEnd: true)
        case .down where row + 1 < rowCount: focus(row: row + 1, column: column, atEnd: false)
        case .left where column > 0: focus(row: row, column: column - 1, atEnd: true)
        case .left where row > 0: focus(row: row - 1, column: columnCount(row: row - 1) - 1, atEnd: true)
        case .right where column + 1 < columnCount(row: row): focus(row: row, column: column + 1, atEnd: false)
        case .right where row + 1 < rowCount: focus(row: row + 1, column: 0, atEnd: false)
        default:
            host?.leaveTable(at: path, forward: direction == .down || direction == .right)
        }
    }
}

extension DocumentModelBridge {
    /// After the caret moved in the main editor: if it landed on a table's line, enter the table
    /// (first row going down or right, last row going up or left).
    @discardableResult
    func enterTableIfNeeded(_ direction: ArrowDirection) -> Bool {
        guard !isCellEditor, selectedRange.length == 0, let ref = lineRef(at: selectedRange.location), ref.info.kind == .table,
              ref.info.path.isEmpty, let table = attachments.table(atTop: ref.block) else { return false }
        let forward = direction == .down || direction == .right
        let row = forward ? 0 : max(table.rowCount - 1, 0)
        let column = forward ? 0 : max(table.columnCount(row: row) - 1, 0)
        return table.focus(row: row, column: column, atEnd: !forward) != nil
    }

    /// In a cell editor: is the caret at the edge the arrow points out of?
    func isAtCellEdge(_ direction: ArrowDirection) -> Bool {
        let range = selectedRange
        guard range.length == 0 else { return false }
        switch direction {
        case .left: return range.location == 0
        case .right: return range.location >= max(storage.length - 1, 0)
        case .up: return lineRef(at: range.location).map { $0.block == 0 && $0.line == 0 } ?? true
        case .down:
            guard let ref = lineRef(at: range.location) else { return true }
            return ref.block == blocks.count - 1 && ref.line == blocks[ref.block].lines.count - 1
        }
    }

    /// Back to the main editor from a table at `path`: before it, or after it (a paragraph is
    /// added when the table is the last block, so there's somewhere to type).
    func leaveTable(at path: [Int], forward: Bool) {
        guard let top = path.first, let start = offset(forTopBlock: top) else { return }
        textView.window?.makeFirstResponder(textView)
        if !forward {
            select(NSRange(location: max(start - 1, 0), length: 0))
            return
        }
        if top + 1 >= root.children.count {
            run { root in
                root.insert([PMNode(type: "paragraph")], at: [top + 1])
                return TextPosition(block: [top + 1], offset: 0)
            }
            return
        }
        select(NSRange(location: start + topBlockLength(top), length: 0))
    }

    /// Arrow key handling for `DocTextView`: returns true when the key was used here.
    func handleArrow(_ direction: ArrowDirection, moveWithTextSystem: () -> Void) -> Bool {
        if let cell, let table = cell.attachment {
            if isAtCellEdge(direction) {
                let before = selectedRange
                if direction == .up || direction == .down {
                    // Wrapped lines: let the text system try first, and leave only if the caret
                    // stayed on the same visual line (on the last line it jumps to the end).
                    let lineBefore = textView.firstRect(forCharacterRange: before, actualRange: nil).minY
                    moveWithTextSystem()
                    let lineAfter = textView.firstRect(forCharacterRange: selectedRange, actualRange: nil).minY
                    if selectedRange != before, lineAfter != lineBefore { return true }
                }
                table.exit(from: cell.row, cell.column, direction)
                return true
            }
            return false
        }
        moveWithTextSystem()
        enterTableIfNeeded(direction)
        return true
    }
}
