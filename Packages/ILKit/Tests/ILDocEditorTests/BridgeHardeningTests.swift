import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Bridge hardening: commands during a composition, self-repair when the buffer drifts, and
/// scoped notifications between views of one document.
@MainActor
struct BridgeHardeningTests {
    @Test func aCommandDuringACompositionCommitsItFirst() throws {
        let e = try Harness(doc(p("Hello ")))
        e.caret([0], 6)
        e.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(e.view.hasMarkedText())
        #expect(e.updates.isEmpty, "nothing goes to Yjs while composing")
        // A toolbar click: the composition is committed as one update, then the list is made.
        e.bridge.toggleList(.bulletList)
        #expect(!e.view.hasMarkedText())
        #expect(e.tree == doc(ul(li(p("Hello か")))))
        #expect(e.updates.count == 2)
        e.checkConsistent()
    }

    @Test func aBufferChangedBehindTheBridgesBackIsRepairedFromYjs() throws {
        let a = try Harness(doc(p("one"), p("two"), p("three")), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        // Something edits the text storage without going through shouldChangeText.
        a.bridge.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "stray ")
        #expect(a.bridge.consistencyProblem() != nil)
        b.caret([2], 5)
        b.type("!")
        try a.receive(b.takeUpdates())
        #expect(a.bridge.repairs == 1)
        a.checkConsistent()
        #expect(a.text == "one\ntwo\nthree!\n")
        // Commands repair first too.
        a.bridge.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
        a.caret([0], 0)
        a.bridge.setHeading(1)
        #expect(a.bridge.repairs == 2)
        a.checkConsistent()
    }

    @Test func editsElsewhereDontRefreshUnrelatedCellEditors() throws {
        let e = try Harness(doc(p("text"), table(row(cell("a"), cell("b")))))
        let t = try #require(e.bridge.attachments.table(atTop: 1))
        let a = try #require(t.editor(row: 0, column: 0)), b = try #require(t.editor(row: 0, column: 1))
        let before = (a.fullRereads, b.fullRereads)
        e.caret([0], 4)
        e.type("!")                       // the main text
        b.select(NSRange(location: 1, length: 0))
        b.textView.insertText("2", replacementRange: NSRange(location: NSNotFound, length: 0)) // another cell
        #expect(a.fullRereads == before.0, "neither change can touch cell a")
        #expect(a.consistencyProblem() == nil && b.consistencyProblem() == nil)
        #expect(e.tree.children[1] == table(row(cell("a"), cell("b2"))))
        e.checkConsistent()
    }
}
