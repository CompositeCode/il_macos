import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Remote updates and undo re-read only the top-level blocks they touched (observe_deep paths),
/// instead of the whole tree.
@MainActor
struct ScopedRefreshTests {

    @Test func remoteEditsInsideABlockRereadOnlyThatBlock() throws {
        let a = try Harness(doc(p("zero"), p("one"), ul(li(p("two"))), table(row(cell("x"))), p("four")))
        let b = try Harness(copyOf: a, clientID: 11)
        let cell = try #require(a.bridge.attachments.table(atTop: 3)?.editor(row: 0, column: 0))
        a.caret([4], 2)
        let before = a.bridge.fullRereads, cellBefore = cell.fullRereads

        b.caret([2, 0, 0], 3)
        b.type(" and a half")
        try a.receive(b.takeUpdates())
        #expect(a.tree == b.tree)
        #expect(a.bridge.fullRereads == before, "typing in block 2 re-reads block 2 only")
        #expect(cell.fullRereads == cellBefore, "a cell editor in another block isn't touched")
        #expect(a.caretPosition == TextPosition(block: [4], offset: 2))

        let cellB = try #require(b.bridge.attachments.table(atTop: 3)?.editor(row: 0, column: 0))
        cellB.select(NSRange(location: 1, length: 0))
        cellB.textView.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
        try a.receive(b.takeUpdates())
        #expect(cell.text == "xy\n")
        #expect(a.bridge.fullRereads == before)

        // Undo is scoped the same way.
        a.caret([0], 4)
        a.type("!")
        a.bridge.undo()
        #expect(a.tree.children[0] == p("zero"))
        #expect(a.bridge.fullRereads == before)

        // A new top-level block shifts indexes: everything is re-read.
        b.caret([4], 4)
        b.enter()
        try a.receive(b.takeUpdates())
        #expect(a.bridge.fullRereads == before + 1)
        #expect(a.tree == b.tree)
        a.checkConsistent()
        #expect(cell.consistencyProblem() == nil)
    }

    @Test func trackingReportsTopLevelIndexes() throws {
        let yrs = YrsDocument(clientID: 1)
        _ = try yrs.replaceContent(with: doc(p("a"), quote(p("b")), p("c")))
        let other = try YrsDocument(state: yrs.encodeStateAsUpdate(), clientID: 2)
        let typing = try #require(try other.insertText("!", at: TextPosition(block: [1, 0], offset: 1), marks: []))
        #expect(try yrs.trackingTopLevelChanges { try yrs.apply(update: typing) } == [1])
        let structure = try #require(try other.replaceChildren(of: [], range: 2..<2, with: [p("new")]))
        #expect(try yrs.trackingTopLevelChanges { try yrs.apply(update: structure) } == nil)
        #expect(try yrs.trackingTopLevelChanges { try yrs.apply(update: typing) } == [], "a duplicate changes nothing")
    }
}
