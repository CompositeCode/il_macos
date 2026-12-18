import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

func spanCell(_ s: String, header: Bool = false, colspan: Int = 1, rowspan: Int = 1, colwidth: [Int]? = nil) -> PMNode {
    var attrs: [String: JSONValue] = ["colspan": .number(Double(colspan)), "rowspan": .number(Double(rowspan))]
    if let colwidth { attrs["colwidth"] = .array(colwidth.map { .number(Double($0)) }) }
    return PMNode(type: header ? "tableHeader" : "tableCell", attrs: attrs, content: [p(s)])
}

/// Tables to production (D-22 gate §9.4): merged cells and column widths as prosemirror-tables
/// stores them, cell selection, copy and paste of cells, Find in cells, lazy cell editors, the
/// table menu and hover buttons, header row/column, and padding ragged tables.
@MainActor
struct TableProductionTests {
    /// | A (2 columns)   | B |
    /// | C (2 rows) | D  | E |
    /// |            | F  | G |
    static let merged = table(
        row(spanCell("A", header: true, colspan: 2, colwidth: [120, 0]), spanCell("B", header: true)),
        row(spanCell("C", rowspan: 2), cell("D"), cell("E")),
        row(cell("F"), cell("G")))

    func tableAttachment(_ e: Harness) throws -> TableAttachment {
        try #require(e.bridge.attachments.table(atTop: e.tree.children.firstIndex { $0.type == "table" } ?? -1))
    }

    /// The grid view at a fixed width, laid out (as in a window).
    func grid(_ t: TableAttachment, width: CGFloat = 600) throws -> TableGridView {
        let view = try #require(t.makeView() as? TableGridView)
        view.frame = NSRect(x: 0, y: 0, width: width, height: view.fittingSize(forWidth: width).height)
        view.layoutSubtreeIfNeeded()
        return view
    }

    // MARK: The grid

    @Test func tableMapPlacesMergedCellsLikeProsemirrorTables() {
        let map = TableMap(Self.merged)
        #expect(map.width == 3 && map.height == 3)
        let a = TableMap.Cell(row: 0, index: 0), c = TableMap.Cell(row: 1, index: 0), f = TableMap.Cell(row: 2, index: 0)
        #expect(map.grid[0] == [a, a, TableMap.Cell(row: 0, index: 1)])
        #expect(map.grid[1][0] == c && map.grid[2][0] == c)
        #expect(map.grid[2][1] == f, "F sits right of C's second row")
        #expect(!map.isRagged)
        #expect(map.columnWidths(Self.merged) == [120, nil, nil])
        // A selection from D to F grows to hold every merged cell it touches.
        #expect(map.rect(enclosing: TableMap.Cell(row: 1, index: 1), f) == CellRect(top: 1, left: 1, bottom: 3, right: 2))
        #expect(map.rect(enclosing: a, TableMap.Cell(row: 1, index: 1)) == CellRect(top: 0, left: 0, bottom: 3, right: 2))
    }

    @Test func rowsAndColumnsThroughMergedCellsWidenThem() {
        var t = Self.merged
        Tables.insertRow(&t, at: 2)                 // through C's rowspan
        #expect(t[path: [1, 0]]?.rowspan == 3)
        #expect(t.children[2].children.count == 2, "the new row has cells only where C doesn't cover it")
        Tables.insertColumn(&t, at: 1)              // through A's colspan
        #expect(t[path: [0, 0]]?.colspan == 3)
        #expect(t[path: [0, 0]]?.colwidth == [120, 0, 0])
        #expect(TableMap(t).width == 4 && !TableMap(t).isRagged)

        var r = Self.merged
        #expect(Tables.removeRow(&r, at: 1))        // C starts here: it moves down, one row shorter
        #expect(r.children.count == 2)
        #expect(r[path: [1, 0]] == spanCell("C"))
        #expect(r.children[1].children.map(\.textContent) == ["C", "F", "G"])
        var c = Self.merged
        #expect(Tables.removeColumn(&c, at: 0))     // A shrinks, C goes
        #expect(c[path: [0, 0]]?.colspan == 1 && c[path: [0, 0]]?.colwidth == nil)
        #expect(c.children.map { $0.children.map(\.textContent) } == [["A", "B"], ["D", "E"], ["F", "G"]])
    }

    @Test func mergeAndSplitCellsFromACellSelection() throws {
        let e = try Harness(doc(p("x"), table(row(cell("1"), cell("2"), cell("3")), row(cell("4"), cell(""), cell("6"))), p("y")))
        let t = try tableAttachment(e)
        t.selectCells(from: (0, 0), to: (1, 1))
        #expect(t.selectedCells.count == 4)
        #expect(t.mergeSelectedCells())
        let merged = try #require(e.tree[path: [1, 0, 0]])
        #expect(merged.colspan == 2 && merged.rowspan == 2)
        #expect(merged.children == [p("1"), p("2"), p("4")], "the content of every non-empty cell")
        #expect(e.tree.children[1].children.map(\.children.count) == [2, 1])
        e.checkConsistent()
        #expect(t.cellSelection == nil)
        #expect(t.splitCell(row: 0, column: 0))
        #expect(e.tree.children[1].children.map(\.children.count) == [3, 3])
        #expect(e.tree[path: [1, 0, 0]]?.children == [p("1"), p("2"), p("4")])
        #expect(e.tree[path: [1, 1, 1]] == cell(""))
        e.checkConsistent()
        // One undo step each.
        e.bridge.undo()
        #expect(e.tree[path: [1, 0, 0]]?.colspan == 2)
    }

    @Test func headerRowAndColumnToggle() throws {
        let e = try Harness(doc(table(row(cell("a"), cell("b")), row(cell("c"), cell("d")))))
        let t = try tableAttachment(e)
        #expect(!Tables.hasHeaderRow(e.tree.children[0]))
        #expect(t.toggleHeaderRow())
        #expect(e.tree.children[0].children[0].children.allSatisfy { $0.type == "tableHeader" })
        #expect(t.toggleHeaderColumn())
        #expect(e.tree[path: [0, 1, 0]]?.type == "tableHeader" && e.tree[path: [0, 1, 1]]?.type == "tableCell")
        #expect(t.toggleHeaderRow())
        #expect(e.tree[path: [0, 0, 0]]?.type == "tableHeader", "still in the header column")
        #expect(e.tree[path: [0, 0, 1]]?.type == "tableCell")
        e.checkConsistent()
    }

    // MARK: Column widths

    @Test func columnWidthsAreWrittenOnEveryCellInTheColumnAndApplied() throws {
        let e = try Harness(doc(Self.merged))
        let t = try tableAttachment(e)
        #expect(t.setColumnWidth(2, to: 90))
        #expect(e.tree[path: [0, 0, 1]]?.colwidth == [90])
        #expect(e.tree[path: [0, 1, 2]]?.colwidth == [90] && e.tree[path: [0, 2, 1]]?.colwidth == [90])
        e.checkConsistent()
        let view = try grid(t)
        let first = view.frame(of: CellRect(top: 1, left: 0, bottom: 2, right: 1))
        let last = view.frame(of: CellRect(top: 1, left: 2, bottom: 2, right: 3))
        #expect(first.width == 120 && last.width == 90)
        // The merged header spans the first two columns and the rule between them.
        let header = view.frame(of: CellRect(top: 0, left: 0, bottom: 1, right: 2))
        let middle = view.frame(of: CellRect(top: 1, left: 1, bottom: 2, right: 2))
        #expect(header.width == first.width + 1 + middle.width)
        // C spans two rows.
        let c = view.frame(of: CellRect(top: 1, left: 0, bottom: 3, right: 1))
        #expect(c.height == view.frame(of: CellRect(top: 1, left: 1, bottom: 2, right: 2)).height + 1 + view.frame(of: CellRect(top: 2, left: 1, bottom: 3, right: 2)).height)
        #expect(t.setColumnWidth(2, to: nil))
        #expect(e.tree[path: [0, 1, 2]]?.colwidth == nil)
    }

    // MARK: Cell selection, copy, delete, paste

    @Test func copyDeleteAndPasteSelectedCells() throws {
        let e = try Harness(doc(table(row(cell("Name", header: true), cell("Qty", header: true)),
                                      row(cell("Apples"), cell("3")), row(cell("Pears"), cell("12")))))
        let t = try tableAttachment(e)
        t.selectCells(from: (1, 0), to: (2, 1))
        let board = NSPasteboard(name: .init("il.test.cells.\(UUID().uuidString)"))
        #expect(t.copySelectedCells(to: board))
        #expect(board.string(forType: .string) == "Apples\t3\nPears\t12")
        #expect(board.string(forType: .html)?.contains("<td><p>Apples</p></td>") == true)
        let copied = try #require(TableAttachment.cells(from: board))
        #expect(copied.children.count == 2 && copied.children[0].children.count == 2)
        // Delete empties the cells but keeps the grid.
        #expect(t.clearSelectedCells())
        #expect(e.tree.children[0].children[1] == row(cell(""), cell("")))
        e.checkConsistent()
        // Pasting at the second column grows the table by a column.
        t.clearCellSelection()
        #expect(t.pasteCells(from: board, at: (1, 1)))
        #expect(e.tree.children[0].children.map { $0.children.map(\.textContent) } == [["Name", "Qty", ""], ["", "Apples", "3"], ["", "Pears", "12"]])
        #expect(t.selectedCells.count == 4, "the pasted cells are selected")
        e.checkConsistent()
        // Tab-separated text from a spreadsheet pastes as cells too.
        board.clearContents()
        board.setString("x\ty", forType: .string)
        t.clearCellSelection()
        #expect(t.pasteCells(from: board, at: (0, 0)))
        #expect(e.tree.children[0].children[0].children.map(\.textContent) == ["x", "y", ""])
    }

    @Test func cellSelectionTakesTheKeyboardAndShiftArrowsExtendIt() throws {
        let e = try Harness(doc(table(row(cell("a"), cell("b"), cell("c")), row(cell("d"), cell("e"), cell("f")))))
        let t = try tableAttachment(e)
        let view = try grid(t)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView?.addSubview(view)
        t.selectCells(from: (0, 0), to: (0, 0))
        #expect(window.firstResponder === view)
        view.moveRightAndModifySelection(nil)
        view.moveDownAndModifySelection(nil)
        #expect(t.selectedRect == CellRect(top: 0, left: 0, bottom: 2, right: 2))
        view.deleteBackward(nil)
        #expect(e.tree.children[0].children.map { $0.children.map(\.textContent) } == [["", "", "c"], ["", "", "f"]])
        view.cancelOperation(nil)
        #expect(t.cellSelection == nil)
        #expect(window.firstResponder === t.existingEditor(row: 1, column: 1)?.textView, "Escape returns to the head cell")
    }

    // MARK: Find in cells

    @Test func findSearchesTableCellsAndSelectsTheMatchInItsCell() throws {
        let e = try Harness(doc(p("Fruit list"), table(row(cell("Name", header: true), cell("Qty", header: true)),
                                                    row(cell("Apples"), cell("3"))), p("Apples are red")))
        let client = try #require(e.bridge.findClient)
        let string = client.string as NSString
        #expect(string.contains("Name") && string.contains("Apples\n3\n"))
        #expect(!string.contains("\u{FFFC}"), "the table's character is replaced by its cells")
        let t = try tableAttachment(e)
        #expect(t.existingEditor(row: 1, column: 0) == nil, "cells are searched without making editors")
        // The first "Apples" is in a cell: the match's view is that cell's editor.
        let match = string.range(of: "Apples")
        var effective = NSRange()
        let view = client.contentView(at: match.location, effectiveCharacterRange: &effective)
        let cellEditor = try #require(t.existingEditor(row: 1, column: 0))
        #expect(view === cellEditor.textView)
        client.selectedRanges = [NSValue(range: match)]
        #expect(cellEditor.selectedRange == NSRange(location: 0, length: 6))
        #expect(client.firstSelectedRange == match || e.bridge.textView.window == nil)
        // The second is in the main text.
        let second = string.range(of: "Apples", options: .backwards)
        #expect(client.contentView(at: second.location, effectiveCharacterRange: &effective) === e.bridge.textView)
        // Replace goes through each view's edit path, into Yjs.
        client.replaceCharacters(in: match, with: "Pears")
        #expect(e.tree[path: [1, 1, 0]] == cell("Pears"))
        client.didReplaceCharacters()
        let again = client.string as NSString
        client.replaceCharacters(in: again.range(of: "Apples"), with: "Plums")
        #expect(e.tree.children[2] == p("Plums are red"))
        e.checkConsistent()
    }

    // MARK: Lazy cell editors

    @Test func staticCellsGetAnEditorOnlyWhenNeeded() throws {
        let e = try Harness(doc(table(row(cell("a"), PMNode(type: "tableCell", attrs: ["colspan": 1, "rowspan": 1], content: [ul(li(p("item")))])),
                                      row(cell("c"), cell("d")))))
        let t = try tableAttachment(e)
        let view = try grid(t)
        #expect(t.existingEditor(row: 0, column: 0) == nil && t.existingEditor(row: 1, column: 1) == nil)
        #expect(t.existingEditor(row: 0, column: 1) != nil, "a cell with a list gets its editor up front")
        #expect(view.subviews.compactMap { $0 as? DocTextView }.count == 1)
        // Remote and structural changes don't make editors either.
        let other = try Harness(copyOf: e, clientID: 11)
        try #require(other.bridge.attachments.table(atTop: 0)?.editor(row: 1, column: 0)).textView
            .insertText("!", replacementRange: NSRange(location: 1, length: 0))
        try e.receive(other.takeUpdates())
        #expect(t.existingEditor(row: 1, column: 0) == nil)
        #expect(t.cellText(row: 1, column: 0) == "c!\n")
        // Focusing a cell (arrow keys, Tab, a click) makes it and shows it in the grid.
        let d = try #require(t.focus(row: 1, column: 1, atEnd: true))
        #expect(d.textView.superview === view)
        #expect(d.text == "d\n")
        e.checkConsistent()
    }

    // MARK: Menu and hover buttons

    @Test func tableMenuAndHoverButtonsChangeTheStructure() throws {
        let e = try Harness(doc(table(row(cell("a"), cell("b")), row(cell("c"), cell("d"))), p("after")))
        let t = try tableAttachment(e)
        let menu = TableMenu.make(for: t, row: 0, column: 1)
        let titles = menu.items.map(\.title)
        for title in ["Insert Row Above", "Insert Row Below", "Insert Column Left", "Insert Column Right", "Delete Row",
                      "Delete Column", "Merge Cells", "Split Cell", "Header Row", "Header Column", "Delete Table"] {
            #expect(titles.contains(title), "\(title)")
        }
        func run(_ title: String) throws {
            let item = try #require(menu.items.first { $0.title == title })
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        #expect(menu.items.first { $0.title == "Merge Cells" }?.isEnabled == false)
        try run("Insert Column Right")
        #expect(e.tree.children[0].children[0].children.map(\.textContent) == ["a", "b", ""])
        try run("Insert Row Above")
        #expect(e.tree.children[0].children.count == 3 && e.tree.children[0].children[0] == row(cell(""), cell(""), cell("")))
        let view = try grid(t)
        view.addRowAtEnd()
        view.addColumnAtEnd()
        #expect(TableMap(e.tree.children[0]).width == 4 && e.tree.children[0].children.count == 4)
        e.checkConsistent()
        try run("Delete Table")
        #expect(e.tree.children.map(\.type) == ["paragraph"])
        e.checkConsistent()
    }

    // MARK: Ragged tables (A-36 unanswered: pad on the next local change, never on receipt)

    @Test func raggedTablesWithMergedCellsArePaddedOnTheNextLocalChangeOnly() throws {
        let a = try Harness(doc(p("x"), table(row(spanCell("wide", colspan: 2)), row(cell("1"), cell("2")))), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        #expect(try tableAttachment(a).insertColumn(at: 2))
        #expect(try tableAttachment(b).insertRow(at: 2))
        try b.receive(a.takeUpdates())
        try a.receive(b.takeUpdates())
        #expect(a.tree == b.tree)
        let map = TableMap(a.tree.children[1])
        #expect(map.holes == [0, 0, 1], "B's row was made two columns wide")
        a.checkConsistent(); b.checkConsistent()
        // Typing in the main text is a local change too, but only structure edits normalize.
        a.caret([0], 1)
        a.enter()
        #expect(TableMap(a.tree.children[2]).holes == [0, 0, 0])
        try b.receive(a.takeUpdates())
        #expect(b.tree == a.tree)
        b.checkConsistent()
    }
}
