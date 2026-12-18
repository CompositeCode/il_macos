import AppKit
import Foundation
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// A 200 × 10 table (2,000 cells): opening the document, showing the table, typing in a cell and
/// in the main text, with lazy cell editors (static text until a cell is used) against one editor
/// per cell (the prototype). Numbers in docs/spikes/D-22-gate.md §9 come from a release build:
/// `swift test -c release -Xswiftc -enable-testing --filter TablePerformanceTests`.
@MainActor
struct TablePerformanceTests {
    static func bigTable(rows: Int = 200, columns: Int = 10) -> PMNode {
        doc(p("Before the table"),
            PMNode(.table, (0..<rows).map { r in
                PMNode(.tableRow, (0..<columns).map { c in cell(r == 0 ? "Column \(c)" : "r\(r) c\(c) value", header: r == 0) })
            }),
            p("After the table"))
    }

    struct Timings {
        var open: Duration, show: Duration, cellKey: Duration, mainKey: Duration, editors: Int
    }

    func measure(eager: Bool) throws -> Timings {
        TableAttachment.eagerCellEditors = eager
        defer { TableAttachment.eagerCellEditors = false }
        let clock = ContinuousClock()
        let tree = Self.bigTable()
        let state = try #require(try YrsDocument(clientID: 1).replaceContent(with: tree))
        var harness: Harness?
        let open = try clock.measure { harness = try Harness(state: state, clientID: 10) }
        let e = try #require(harness)
        let t = try #require(e.bridge.attachments.table(atTop: 1))
        var view: TableGridView?
        let show = clock.measure {
            view = t.makeView() as? TableGridView
            view?.frame = NSRect(x: 0, y: 0, width: 900, height: view?.fittingSize(forWidth: 900).height ?? 0)
            view?.layoutSubtreeIfNeeded()
            view?.display()
        }
        let cellEditor = try #require(t.focus(row: 100, column: 5, atEnd: true))
        let cellKey = clock.measure { for _ in 0..<20 { cellEditor.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) } } / 20
        e.caret([0], 6)
        let mainKey = clock.measure { for _ in 0..<20 { e.type("y") } } / 20
        e.checkConsistent()
        #expect(cellEditor.consistencyProblem() == nil)
        _ = view
        return Timings(open: open, show: show, cellKey: cellKey, mainKey: mainKey, editors: t.allEditors.count)
    }

    @Test func twoHundredByTenTable() throws {
        let lazy = try measure(eager: false)
        let eager = try measure(eager: true)
        #expect(lazy.editors == 1, "only the cell that was typed in")
        #expect(eager.editors == 2_000)
        print("""
        200×10 table (2,000 cells):
          lazy:  open \(lazy.open), show table \(lazy.show), cell keystroke \(lazy.cellKey), main keystroke \(lazy.mainKey), editors \(lazy.editors)
          eager: open \(eager.open), show table \(eager.show), cell keystroke \(eager.cellKey), main keystroke \(eager.mainKey), editors \(eager.editors)
        """)
    }
}
