import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Tables without `NSTextTable`: one attachment line in the main editor, one scoped bridge per cell.
@MainActor
struct TableTests {
    let base = doc(p("before"),
                   table(row(cell("Name", header: true), cell("Qty", header: true)),
                         row(cell("Apples"), cell("3"))),
                   p("after"))

    func tableAttachment(_ e: Harness) throws -> TableAttachment {
        try #require(e.bridge.attachments.table(atTop: e.tree.children.firstIndex { $0.type == "table" } ?? -1))
    }

    @Test func aTableIsOneAttachmentLineWithACellEditorPerCell() throws {
        let e = try Harness(base)
        #expect(e.text == "before\n\u{FFFC}\nafter\n")
        let t = try tableAttachment(e)
        #expect(t.rowCount == 2 && t.columnCount(row: 0) == 2)
        let qty = try #require(t.editor(row: 1, column: 1))
        #expect(qty.text == "3\n")
        #expect(qty.isCellEditor)
        e.checkConsistent()
        #expect(qty.consistencyProblem() == nil)
    }

    @Test func typingInACellWritesTheCellAndKeepsTheMainEditorInStep() throws {
        let e = try Harness(base)
        let t = try tableAttachment(e)
        let qty = try #require(t.editor(row: 1, column: 1))
        qty.select(NSRange(location: 1, length: 0))
        qty.textView.insertText("0 kg", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(e.tree.children[1] == table(row(cell("Name", header: true), cell("Qty", header: true)),
                                            row(cell("Apples"), cell("30 kg"))))
        #expect(e.updates.count == 1)
        e.checkConsistent()
        #expect(qty.consistencyProblem() == nil)
        // Return inside a cell adds a paragraph in the cell (cells hold block+); Backspace at the
        // start of a cell doesn't escape it.
        qty.textView.insertNewline(nil)
        qty.textView.insertText("fresh", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(e.tree[path: [1, 1, 1]]?.children.count == 2)
        let name = try #require(t.editor(row: 1, column: 0))
        name.select(NSRange(location: 0, length: 0))
        name.textView.deleteBackward(nil)
        #expect(e.tree[path: [1, 1, 0]] == cell("Apples"))
        e.checkConsistent()
    }

    @Test func rowAndColumnCommandsKeepCellEditors() throws {
        let e = try Harness(base)
        let t = try tableAttachment(e)
        let apples = try #require(t.editor(row: 1, column: 0))
        #expect(t.insertRow(at: 2))
        #expect(t.insertColumn(at: 1))
        #expect(e.tree.children[1] == table(row(cell("Name", header: true), cell("", header: true), cell("Qty", header: true)),
                                            row(cell("Apples"), cell(""), cell("3")),
                                            row(cell(""), cell(""), cell(""))))
        #expect(try tableAttachment(e) === t, "the attachment (and its view) is updated in place")
        #expect(t.editor(row: 1, column: 0) === apples, "editors of surviving cells are kept")
        #expect(t.editor(row: 2, column: 2)?.text == "\n")
        #expect(t.removeColumn(at: 0))
        #expect(t.removeRow(at: 1))
        #expect(e.tree.children[1] == table(row(cell("", header: true), cell("Qty", header: true)), row(cell(""), cell(""))))
        e.checkConsistent()
        for r in 0..<t.rowCount { for c in 0..<t.columnCount(row: r) { #expect(t.editor(row: r, column: c)?.consistencyProblem() == nil) } }
    }

    @Test func tabInTheLastCellAddsARow() throws {
        let e = try Harness(base)
        let t = try tableAttachment(e)
        let last = try #require(t.editor(row: 1, column: 1))
        last.select(NSRange(location: 0, length: 0))
        last.textView.insertTab(nil)
        #expect(t.rowCount == 3)
        #expect(e.tree.children[1].children.count == 3)
        e.checkConsistent()
    }

    @Test func insertTableFromTheToolbar() throws {
        let e = try Harness(doc(p("x")))
        e.caret([0], 1)
        e.bridge.insertTable(rows: 2, columns: 3)
        #expect(e.tree.children.map(\.type) == ["paragraph", "table", "paragraph"])
        #expect(Tables.columnCount(e.tree.children[1]) == 3)
        e.checkConsistent()
    }

    @Test func concurrentCellEditsAndStructureChangesConverge() throws {
        let a = try Harness(base, clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        let ta = try tableAttachment(a), tb = try tableAttachment(b)
        // A types in a cell while B adds a row above it and types in another cell.
        let qtyA = try #require(ta.editor(row: 1, column: 1))
        qtyA.select(NSRange(location: 1, length: 0))
        qtyA.textView.insertText("5", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(tb.insertRow(at: 1))
        let nameB = try #require(tb.editor(row: 2, column: 0))
        nameB.select(NSRange(location: 6, length: 0))
        nameB.textView.insertText(" (green)", replacementRange: NSRange(location: NSNotFound, length: 0))
        try b.receive(a.takeUpdates())
        try a.receive(b.takeUpdates())
        #expect(a.tree == b.tree)
        #expect(a.tree.children[1] == table(row(cell("Name", header: true), cell("Qty", header: true)),
                                            row(cell(""), cell("")),
                                            row(cell("Apples (green)"), cell("35"))))
        a.checkConsistent(); b.checkConsistent()
        // A's cell editor followed its cell down a row.
        #expect(ta.editor(row: 2, column: 1)?.text == "35\n")
        #expect(ta.editor(row: 2, column: 1)?.consistencyProblem() == nil)
    }

    @Test func concurrentAddRowAndAddColumnLeaveARaggedTableThatRendersAndIsFixedOnTheNextEdit() throws {
        let a = try Harness(base, clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        #expect(try tableAttachment(a).insertColumn(at: 2))
        #expect(try tableAttachment(b).insertRow(at: 2))
        try b.receive(a.takeUpdates())
        try a.receive(b.takeUpdates())
        #expect(a.tree == b.tree)
        // B's new row was made with 2 cells: the merged table is ragged (3, 3, 2) on both sides.
        #expect(a.tree.children[1].children.map(\.children.count) == [3, 3, 2])
        a.checkConsistent(); b.checkConsistent()
        // Nothing is "fixed" automatically on a remote change (two clients padding at once would
        // double the padding); the next local structure edit normalizes, like fixTables.
        #expect(try tableAttachment(a).insertRow(at: 3))
        #expect(a.tree.children[1].children.map(\.children.count) == [3, 3, 3, 3])
        try b.receive(a.takeUpdates())
        #expect(b.tree == a.tree)
        b.checkConsistent()
    }

    @Test func cellEditorsFollowTheTableWhenBlocksAreInsertedAboveIt() throws {
        let a = try Harness(base, clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        let t = try tableAttachment(a)
        let apples = try #require(t.editor(row: 1, column: 0))
        apples.select(NSRange(location: 3, length: 3)) // "les"
        b.caret([0], 0)
        b.enter(); b.enter()                           // two paragraphs above the table
        try a.receive(b.takeUpdates())
        #expect(t.path == [3])
        #expect((apples.text as NSString).substring(with: apples.selectedRange) == "les", "the cell's selection survives")
        apples.select(NSRange(location: 6, length: 0))
        apples.textView.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(a.tree[path: [3, 1, 0]] == cell("Apples!"))
        a.checkConsistent()
        #expect(apples.consistencyProblem() == nil)
    }

    @Test func undoInACellUndoesTheCellEdit() throws {
        let e = try Harness(base)
        let t = try tableAttachment(e)
        let qty = try #require(t.editor(row: 1, column: 1))
        qty.select(NSRange(location: 1, length: 0))
        qty.textView.insertText("00", replacementRange: NSRange(location: NSNotFound, length: 0))
        qty.undo()
        #expect(e.tree == base)
        e.checkConsistent()
        #expect(qty.consistencyProblem() == nil)
    }
}
