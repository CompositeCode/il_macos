import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Input methods (marked text), undo/redo, and remote updates landing while you work.
@MainActor
struct InputMethodAndUndoTests {
    private let none = NSRange(location: NSNotFound, length: 0)

    // MARK: IME

    @Test func markedTextIsNotWrittenUntilCommitted() throws {
        let e = try Harness(doc(p("Hello"), p("second")))
        e.caret([0], 5)
        // Japanese input: k → か → かん → 漢 (candidate) → commit 漢字.
        e.view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        #expect(e.view.hasMarkedText())
        e.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        e.view.setMarkedText("かん", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        e.view.setMarkedText("漢", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        #expect(e.updates.isEmpty, "nothing goes to Yjs while composing")
        #expect(e.text == "Hello漢\nsecond\n", "the buffer shows the marked text")
        #expect(e.tree == doc(p("Hello"), p("second")))
        e.view.insertText("漢字", replacementRange: none)
        #expect(!e.view.hasMarkedText())
        #expect(e.tree == doc(p("Hello漢字"), p("second")))
        #expect(e.updates.count == 1, "one update for the whole composition")
        e.checkConsistent()
    }

    @Test func remoteUpdatesWaitForTheCompositionToEnd() throws {
        let a = try Harness(doc(p("Hello"), p("second")), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        a.caret([0], 5)
        a.view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        // A collaborator types in the same paragraph and adds one before it.
        b.caret([0], 0)
        b.type(">> ")
        b.caret([0], 0)
        b.enter()
        try a.receive(b.takeUpdates())
        #expect(a.document.pendingRemoteChanges == 2, "queued while marked text is showing")
        #expect(a.text == "Helloni\nsecond\n", "the marked range isn't rewritten under the input method")
        a.view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        a.view.insertText("日本", replacementRange: none)
        #expect(a.document.pendingRemoteChanges == 0)
        #expect(a.tree == doc(p(""), p(">> Hello日本"), p("second")))
        // The caret is still right after the committed text.
        #expect(a.caretPosition == TextPosition(block: [1], offset: 10))
        a.checkConsistent()
        try b.receive(a.takeUpdates())
        #expect(b.tree == a.tree)
        b.checkConsistent()
    }

    @Test func unmarkCommitsAndCancelWritesNothing() throws {
        let e = try Harness(doc(p("ab")))
        e.caret([0], 1)
        e.view.setMarkedText("ü", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        e.view.unmarkText() // dead-key style commit of what is marked
        #expect(e.tree == doc(p("aüb")))
        e.caret([0], 3)
        e.view.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        e.view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none) // Escape
        e.view.unmarkText()
        #expect(e.tree == doc(p("aüb")))
        #expect(e.updates.count == 1)
        e.checkConsistent()
    }

    @Test func composingOverASelectionAcrossBlocksDeletesItFirst() throws {
        let e = try Harness(doc(p("Hello"), p("World")))
        e.select(from: ([0], 2), to: ([1], 3))
        e.view.setMarkedText("ж", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        e.view.insertText("ж", replacementRange: none)
        #expect(e.tree == doc(p("Heжld")))
        e.checkConsistent()
    }

    // MARK: Undo / redo

    @Test func undoAndRedoTypingAndStructure() throws {
        let e = try Harness(doc(p("Hello")))
        e.caret([0], 5)
        e.type(" there")
        e.document.breakUndoGroup()
        e.enter()
        e.type("next")
        #expect(e.tree == doc(p("Hello there"), p("next")))
        e.bridge.undo() // "next"
        #expect(e.tree == doc(p("Hello there"), p("")))
        e.bridge.undo() // the split
        #expect(e.tree == doc(p("Hello there")))
        e.bridge.undo() // " there"
        #expect(e.tree == doc(p("Hello")))
        e.checkConsistent()
        e.bridge.redo()
        e.bridge.redo()
        #expect(e.tree == doc(p("Hello there"), p("")))
        e.checkConsistent()
        #expect(e.updates.count == 3 + 3 + 2, "undo and redo send updates like any edit")
    }

    @Test func undoRevertsOnlyYourOwnChanges() throws {
        let a = try Harness(doc(p("shared")), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        a.caret([0], 6)
        a.type(" by A")
        b.caret([0], 0)
        b.type("B: ")
        try a.receive(b.takeUpdates())
        #expect(a.tree == doc(p("B: shared by A")))
        a.bridge.undo()
        #expect(a.tree == doc(p("B: shared")), "B's typing stays")
        try b.receive(a.takeUpdates())
        #expect(b.tree == a.tree)
        a.checkConsistent()
        b.checkConsistent()
    }

    // MARK: Remote updates and the local selection

    @Test func remoteEditsKeepTheLocalSelection() throws {
        let a = try Harness(doc(p("Hello world"), p("tail")), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        a.select(from: ([0], 6), to: ([0], 11)) // "world"
        b.caret([0], 0)
        b.type("Big ")             // before the selection, same paragraph
        b.caret([0], 0)
        b.enter()                  // and a new paragraph before it
        b.caret([2], 4)
        b.type("!")                // after it
        try a.receive(b.takeUpdates())
        let selected = (a.text as NSString).substring(with: a.bridge.selectedRange)
        #expect(selected == "world")
        #expect(a.bridge.position(at: a.bridge.selectedRange.location) == TextPosition(block: [1], offset: 10))
        a.checkConsistent()
    }

    @Test func remoteEditsKeepTheCaretInAnEmptyBlockAndInsideLists() throws {
        let a = try Harness(doc(p("top"), p(""), ul(li(p("one")), li(p("two")))), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        a.caret([1], 0)                // empty paragraph: anchored to the element, not a text run
        b.caret([0], 0)
        b.enter()
        try a.receive(b.takeUpdates())
        #expect(a.caretPosition == TextPosition(block: [2], offset: 0))
        a.caret([3, 1, 0], 2)          // inside "two"
        b.caret([3, 0, 0], 3)
        b.enter()                      // a new item before it
        b.type("new")
        try a.receive(b.takeUpdates())
        #expect(a.caretPosition == TextPosition(block: [3, 2, 0], offset: 2))
        a.checkConsistent()
    }

    @Test func aRemoteDeleteOfTheCaretBlockFallsBackGracefully() throws {
        let a = try Harness(doc(p("keep"), p("doomed"), p("after")), clientID: 10)
        let b = try Harness(copyOf: a, clientID: 11)
        a.caret([1], 3)
        b.select(from: ([0], 4), to: ([2], 0))
        b.backspace()
        try a.receive(b.takeUpdates())
        #expect(a.tree == doc(p("keepafter")))
        #expect(a.bridge.selectedRange.location <= a.text.utf16.count)
        a.type("x") // still editable
        a.checkConsistent()
    }
}
