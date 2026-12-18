import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Edits made through the text view (the same calls the keyboard makes) become the right Yjs
/// tree, and the buffer stays equal to a fresh render of it.
@MainActor
struct BlockEditingTests {

    // MARK: Typing and deleting inside a block

    @Test func typingDeletingAndReplacingInsideABlock() throws {
        let e = try Harness(doc(p(text("Plain "), text("bold", bold), text(" end"))))
        e.caret([0], 10)                       // after "bold": typing continues the bold run
        e.type("er")
        #expect(e.tree == doc(p(text("Plain "), text("bolder", bold), text(" end"))))
        e.caret([0], 0)                        // at the start: marks of the next character (none)
        e.type("A ")
        #expect(e.tree == doc(p(text("A Plain "), text("bolder", bold), text(" end"))))
        e.select(from: ([0], 2), to: ([0], 8)) // "Plain " replaced: marks of the replaced text
        e.type("Very ")
        #expect(e.tree == doc(p(text("A Very "), text("bolder", bold), text(" end"))))
        e.caret([0], 7)
        e.backspace()
        #expect(e.tree.children[0].textContent == "A Verybolder end")
        e.forwardDelete()
        #expect(e.tree.children[0].textContent == "A Veryolder end")
        e.checkConsistent()
    }

    @Test func emojiAndSurrogatesUseUTF16Offsets() throws {
        let e = try Harness(doc(p("ab")))
        e.caret([0], 1)
        e.type("👩‍💻")
        e.type("é")
        #expect(e.tree == doc(p("a👩‍💻éb")))
        e.backspace() // é
        e.backspace() // the whole emoji cluster (NSTextView deletes by composed character)
        #expect(e.tree == doc(p("ab")))
        e.checkConsistent()
    }

    // MARK: Return

    @Test func returnSplitsParagraphsAndHeadings() throws {
        let e = try Harness(doc(h(2, "Heading"), p("Hello world")))
        e.caret([1], 5)
        e.enter()
        #expect(e.tree == doc(h(2, "Heading"), p("Hello"), p(" world")))
        #expect(e.caretPosition == TextPosition(block: [2], offset: 0))
        e.caret([0], 7) // end of heading → a paragraph follows
        e.enter()
        e.type("Body")
        #expect(e.tree == doc(h(2, "Heading"), p("Body"), p("Hello"), p(" world")))
        e.caret([0], 4) // middle of heading → two headings
        e.enter()
        #expect(e.tree.children[0] == h(2, "Head") && e.tree.children[1] == h(2, "ing"))
        e.checkConsistent()
    }

    @Test func returnSplitsListItemsAndLiftsAnEmptyOne() throws {
        let e = try Harness(doc(ul(li(p("one")), li(p("two")))))
        e.caret([0, 0, 0], 3)
        e.enter()
        e.type("new")
        #expect(e.tree == doc(ul(li(p("one")), li(p("new")), li(p("two")))))
        e.caret([0, 2, 0], 3)
        e.enter()                              // a new empty item…
        #expect(e.tree.children[0].children.count == 4)
        e.enter()                              // …Return again lifts it out of the list
        #expect(e.tree == doc(ul(li(p("one")), li(p("new")), li(p("two"))), p("")))
        #expect(e.caretPosition == TextPosition(block: [1], offset: 0))
        e.checkConsistent()
    }

    @Test func returnInATaskItemMakesAnOpenTask() throws {
        let e = try Harness(doc(tasks(task(true, p("done thing")))))
        e.caret([0, 0, 0], 4)
        e.enter()
        #expect(e.tree == doc(tasks(task(true, p("done")), task(false, p(" thing")))))
        e.checkConsistent()
    }

    @Test func returnInACodeBlockInsertsANewline() throws {
        let e = try Harness(doc(code("let x = 1")))
        e.caret([0], 9)
        e.enter()
        e.type("print(x)")
        #expect(e.tree == doc(code("let x = 1\nprint(x)")))
        #expect(e.text == "let x = 1\u{2028}print(x)\n")
        e.checkConsistent()
    }

    @Test func shiftReturnInsertsAHardBreak() throws {
        let e = try Harness(doc(p("line one")))
        e.caret([0], 4)
        e.bridge.insertHardBreak()
        #expect(e.tree == doc(p(text("line"), PMNode(.hardBreak), text(" one"))))
        e.backspace() // deletes the hard break (an inline leaf) as one character
        #expect(e.tree == doc(p("line one")))
        e.checkConsistent()
    }

    // MARK: Backspace and Delete at block boundaries

    @Test func backspaceAtBlockStartJoins() throws {
        let e = try Harness(doc(p("Hello"), h(3, "World")))
        e.caret([1], 0)
        e.backspace()
        #expect(e.tree == doc(p("HelloWorld")))
        #expect(e.caretPosition == TextPosition(block: [0], offset: 5))
        e.checkConsistent()
    }

    @Test func backspaceInListItems() throws {
        let e = try Harness(doc(ul(li(p("one")), li(p("two"), ul(li(p("nested")))))))
        e.caret([0, 1, 0], 0)  // start of "two": joins into "one", its sub-list moves along
        e.backspace()
        #expect(e.tree == doc(ul(li(p("onetwo"), ul(li(p("nested")))))))
        e.caret([0, 0, 0], 0)  // start of the first item: lifted out of the list
        e.backspace()
        #expect(e.tree == doc(p("onetwo"), ul(li(p("nested")))))
        e.checkConsistent()
    }

    @Test func backspaceLiftsOutOfAQuoteAndTurnsAFirstHeadingIntoAParagraph() throws {
        let e = try Harness(doc(h(1, "Top"), quote(p("quoted"), p("more"))))
        e.caret([1, 0], 0)
        e.backspace()
        #expect(e.tree == doc(h(1, "Top"), p("quoted"), quote(p("more"))))
        e.caret([0], 0)
        e.backspace()
        #expect(e.tree.children[0] == p("Top"))
        e.checkConsistent()
    }

    @Test func backspaceAfterARuleOrEmbedDeletesIt() throws {
        let e = try Harness(doc(p("a"), PMNode(.horizontalRule), p("b"), embed("https://interlinedlist.com/m/1", "msg"), p("c")))
        e.caret([2], 0)
        e.backspace()
        #expect(e.tree == doc(p("a"), p("b"), embed("https://interlinedlist.com/m/1", "msg"), p("c")))
        e.caret([3], 0)
        e.backspace()
        #expect(e.tree == doc(p("a"), p("b"), p("c")))
        e.checkConsistent()
    }

    @Test func deleteAtBlockEndJoinsTheNextBlock() throws {
        let e = try Harness(doc(p("Hello"), ul(li(p("item")))))
        e.caret([0], 5)
        e.forwardDelete()
        #expect(e.tree == doc(p("Helloitem")))
        e.checkConsistent()
    }

    // MARK: Tab / Shift-Tab

    @Test func tabAndShiftTabIndentListItems() throws {
        let e = try Harness(doc(ul(li(p("a")), li(p("b")), li(p("c")))))
        e.caret([0, 1, 0], 1)
        e.tab()
        #expect(e.tree == doc(ul(li(p("a"), ul(li(p("b")))), li(p("c")))))
        #expect(e.caretPosition == TextPosition(block: [0, 0, 1, 0, 0], offset: 1))
        e.caret([0, 1, 0], 0)
        e.tab() // joins the existing nested list
        #expect(e.tree == doc(ul(li(p("a"), ul(li(p("b")), li(p("c")))))))
        e.caret([0, 0, 1, 0, 0], 0)
        e.shiftTab() // "b" back out; "c" (after it) becomes its sub-list
        #expect(e.tree == doc(ul(li(p("a")), li(p("b"), ul(li(p("c")))))))
        e.caret([0, 0, 0], 0)
        e.shiftTab() // a top-level item lifts out of the list
        #expect(e.tree == doc(p("a"), ul(li(p("b"), ul(li(p("c")))))))
        e.checkConsistent()
    }

    @Test func tabOnTheFirstItemDoesNothingAndTabOutsideListsInsertsATab() throws {
        let e = try Harness(doc(ul(li(p("a"))), p("x")))
        e.caret([0, 0, 0], 0)
        e.tab()
        #expect(e.tree == doc(ul(li(p("a"))), p("x")))
        e.caret([1], 1)
        e.tab()
        #expect(e.tree == doc(ul(li(p("a"))), p("x\t")))
        e.checkConsistent()
    }

    @Test func taskListsSinkIntoNestedTaskLists() throws {
        let e = try Harness(doc(tasks(task(false, p("a")), task(true, p("b")))))
        e.caret([0, 1, 0], 0)
        e.tab()
        #expect(e.tree == doc(tasks(task(false, p("a"), tasks(task(true, p("b")))))))
        e.checkConsistent()
    }

    // MARK: Block types, tasks, lists, marks

    @Test func headingLevelChangesAndBack() throws {
        let e = try Harness(doc(p("Title"), p("body")))
        e.caret([0], 2)
        e.bridge.setHeading(2)
        #expect(e.tree == doc(h(2, "Title"), p("body")))
        e.bridge.setHeading(4)
        #expect(e.tree == doc(h(4, "Title"), p("body")))
        e.bridge.setHeading(nil)
        #expect(e.tree == doc(p("Title"), p("body")))
        #expect(e.caretPosition == TextPosition(block: [0], offset: 2))
        e.checkConsistent()
    }

    @Test func toggleTaskByCharacterIndexAndCheckboxHitTest() throws {
        let e = try Harness(doc(p("intro"), tasks(task(false, p("open")), task(true, p("done")))))
        let line = try #require(e.bridge.offset(for: TextPosition(block: [1, 0, 0], offset: 0)))
        #expect(e.bridge.toggleTask(atCharacterIndex: line))
        #expect(e.tree == doc(p("intro"), tasks(task(true, p("open")), task(true, p("done")))))
        // The checkbox is drawn in the margin by BlockLayoutFragment; clicking it toggles.
        let layout = try #require(e.view.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        var hits: [Int] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { fragment in
            if let block = fragment as? BlockLayoutFragment, let decoration = block.decoration, case .task = decoration.marker {
                let box = BlockLayoutFragment.markerRect(for: decoration, in: fragment.layoutFragmentFrame)
                let point = NSPoint(x: box.midX + e.view.textContainerOrigin.x, y: box.midY + e.view.textContainerOrigin.y)
                if let index = e.view.checkboxCharacterIndex(at: point) { hits.append(index) }
            }
            return true
        }
        #expect(hits.count == 2)
        if let second = hits.last { e.bridge.toggleTask(atCharacterIndex: second) }
        #expect(e.tree == doc(p("intro"), tasks(task(true, p("open")), task(false, p("done")))))
        e.checkConsistent()
    }

    @Test func listToggles() throws {
        let e = try Harness(doc(p("item")))
        e.caret([0], 2)
        e.bridge.toggleList(.bulletList)
        #expect(e.tree == doc(ul(li(p("item")))))
        e.bridge.toggleList(.taskList)
        #expect(e.tree == doc(tasks(task(false, p("item")))))
        e.bridge.toggleList(.taskList)
        #expect(e.tree == doc(p("item")))
        e.checkConsistent()
    }

    @Test func marksOnSelectionsAndStoredMarks() throws {
        let e = try Harness(doc(p("one two"), p("three")))
        e.select(from: ([0], 4), to: ([1], 2))
        e.bridge.toggleMark(bold)
        #expect(e.tree == doc(p(text("one "), text("two", bold)), p(text("th", bold), text("ree"))))
        e.bridge.toggleMark(bold) // all bold → removed
        #expect(e.tree == doc(p("one two"), p("three")))
        e.caret([1], 5)
        e.bridge.toggleMark(italic) // no selection: the next typing is italic
        e.type("!")
        #expect(e.tree == doc(p("one two"), p(text("three"), text("!", italic))))
        e.checkConsistent()
    }

    // MARK: Selections across blocks, paste, leaves

    @Test func deletingAndTypingOverASelectionAcrossBlocks() throws {
        let e = try Harness(doc(p("Hello"), ul(li(p("one")), li(p("two"))), p("World")))
        e.select(from: ([0], 3), to: ([2], 2))
        e.type("p, w")
        #expect(e.tree == doc(p("Help, wrld")))
        e.checkConsistent()
    }

    @Test func pasteMultipleLines() throws {
        let e = try Harness(doc(p("ab"), ul(li(p("x")))))
        e.caret([0], 1)
        e.bridge.paste("1\n2\n3")
        #expect(e.tree == doc(p("a1"), p("2"), p("3b"), ul(li(p("x")))))
        e.caret([3, 0, 0], 1)
        e.bridge.paste("y\nz")
        #expect(e.tree == doc(p("a1"), p("2"), p("3b"), ul(li(p("xy")), li(p("z")))))
        e.checkConsistent()
    }

    @Test func insertingAndTypingAroundLeaves() throws {
        let e = try Harness(doc(p("before"), p("")))
        e.caret([1], 0)
        e.bridge.insertEmbed(url: "https://interlinedlist.com/lists/l_1", label: "Reading list")
        #expect(e.tree == doc(p("before"), embed("https://interlinedlist.com/lists/l_1", "Reading list"), p("")))
        #expect(e.caretPosition == TextPosition(block: [2], offset: 0))
        e.caret([0], 6)
        e.bridge.insertBlock(PMNode(.horizontalRule))
        #expect(e.tree.children.map(\.type) == ["paragraph", "horizontalRule", "paragraph", "ilEmbed", "paragraph"])
        // Select only the rule and type: it's replaced by a paragraph with the text.
        let rule = try #require(e.bridge.offset(for: TextPosition(block: [2], offset: 0))) - 2
        e.bridge.select(NSRange(location: rule, length: 1))
        e.type("x")
        #expect(e.tree.children.map(\.type) == ["paragraph", "paragraph", "paragraph", "ilEmbed", "paragraph"])
        e.checkConsistent()
    }
}
