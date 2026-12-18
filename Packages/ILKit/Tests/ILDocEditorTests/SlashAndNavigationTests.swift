import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Slash commands, arrow keys into and out of tables, and dropping a dragged block.
@MainActor
struct SlashAndNavigationTests {

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<60 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func harness(_ content: PMNode) throws -> (Harness, FakeEmbeds) {
        let e = try Harness(content)
        let embeds = FakeEmbeds()
        embeds.results = [
            EmbedSuggestion(kind: .list, title: "Reading log", subtitle: "12 rows", url: "https://interlinedlist.com/lists/l_1"),
            EmbedSuggestion(kind: .list, title: "Recipes", subtitle: "4 rows", url: "https://interlinedlist.com/lists/l_2"),
            EmbedSuggestion(kind: .document, title: "Engine design", subtitle: "Document", url: "https://interlinedlist.com/docs/d_1"),
        ]
        e.bridge.embeds = embeds
        e.bridge.slashMenu.debounce = .milliseconds(1)
        return (e, embeds)
    }

    // MARK: Slash commands

    @Test func slashListsCommandsThenSearchesAndInsertsAnEmbed() async throws {
        let (e, embeds) = try harness(doc(p("intro"), p("")))
        let menu = e.bridge.slashMenu
        e.caret([1], 0)
        e.type("/")
        #expect(menu.isOpen)
        #expect(menu.items == SlashCommand.allCases.map(SlashMenu.Item.command))
        e.type("l")
        #expect(menu.items == [.command(.list)])
        e.enter()                                       // completes the command
        #expect(e.tree.children[1] == p("/list "))
        e.type("re")
        await waitFor { menu.items.count == 2 }
        #expect(embeds.searches.last.map { $0.0 == .list && $0.1 == "re" } == true)
        #expect(menu.items.count == 2)
        e.view.moveDown(nil)                            // arrows move in the menu, not the text
        #expect(menu.selected == 1)
        #expect(e.caretPosition == TextPosition(block: [1], offset: 8))
        e.enter()
        #expect(e.tree == doc(p("intro"), embed("https://interlinedlist.com/lists/l_2", "Recipes"), p("")))
        #expect(e.caretPosition == TextPosition(block: [2], offset: 0))
        #expect(!menu.isOpen)
        e.checkConsistent()
    }

    @Test func slashEmbedTakesALinkAndEscapeDismisses() throws {
        let (e, _) = try harness(doc(p("")))
        let menu = e.bridge.slashMenu
        e.caret([0], 0)
        e.type("/embed https://interlinedlist.com/@grace/m/m_1")
        #expect(menu.items == [.link("https://interlinedlist.com/@grace/m/m_1")])
        e.tab()
        #expect(e.tree.children[0] == PMNode(.ilEmbed, attrs: ["url": "https://interlinedlist.com/@grace/m/m_1"]))

        e.caret([1], 0)
        e.type("/do")
        #expect(menu.isOpen)
        e.view.cancelOperation(nil)                     // Escape
        #expect(!menu.isOpen)
        e.enter()                                       // Return is a plain Return again
        #expect(e.tree.children.count == 3 && e.tree.children[1] == p("/do"))
        e.checkConsistent()
    }

    @Test func slashOnlyAtTheStartOfAParagraph() throws {
        let (e, _) = try harness(doc(p("text"), ul(li(p("")))))
        e.caret([0], 4)
        e.type("/")
        #expect(!e.bridge.slashMenu.isOpen)
        e.caret([1, 0, 0], 0)
        e.type("/")
        #expect(!e.bridge.slashMenu.isOpen, "not in a list item's first paragraph")
        #expect(SlashQuery.parse("/list my books") == SlashQuery(command: .list, prefix: "", query: "my books"))
        #expect(SlashQuery.parse("/x") == nil)
        #expect(SlashQuery.parse("/ list") == nil)
        #expect(SlashQuery.parse("/") == SlashQuery(command: nil, prefix: "", query: ""))
    }

    // MARK: Arrow keys and tables

    @Test func arrowKeysEnterLeaveAndCrossTableCells() throws {
        let e = try Harness(doc(p("before"), table(row(cell("A"), cell("B")), row(cell("C"), cell("D"))), p("after")))
        let t = try #require(e.bridge.attachments.table(atTop: 1))
        e.caret([0], 6)
        e.view.moveRight(nil)                           // onto the table's line → its first cell
        #expect(t.lastFocused === t.editor(row: 0, column: 0))
        let a = try #require(t.editor(row: 0, column: 0))
        a.select(NSRange(location: 1, length: 0))
        a.textView.moveRight(nil)                       // end of A → start of B
        #expect(t.lastFocused === t.editor(row: 0, column: 1))
        let b = try #require(t.editor(row: 0, column: 1))
        b.textView.moveDown(nil)                        // B → D
        #expect(t.lastFocused === t.editor(row: 1, column: 1))
        let d = try #require(t.editor(row: 1, column: 1))
        d.select(NSRange(location: 1, length: 0))
        d.textView.moveRight(nil)                       // past the last cell → after the table
        #expect(e.bridge.selectedRange.location == e.bridge.offset(for: TextPosition(block: [2], offset: 0)))
        let c = try #require(t.editor(row: 1, column: 0))
        c.select(NSRange(location: 0, length: 0))
        c.textView.moveLeft(nil)                        // start of C → end of B
        #expect(t.lastFocused === b && b.selectedRange.location == 1)
        a.select(NSRange(location: 0, length: 0))
        a.textView.moveUp(nil)                          // above the first row → before the table
        #expect(e.bridge.selectedRange.location == 6)
        e.checkConsistent()
    }

    @Test func leavingATableAtTheEndAddsAParagraph() throws {
        let e = try Harness(doc(p("x"), table(row(cell("only")))))
        let t = try #require(e.bridge.attachments.table(atTop: 1))
        let only = try #require(t.editor(row: 0, column: 0))
        only.select(NSRange(location: 4, length: 0))
        only.textView.moveDown(nil)
        #expect(e.tree.children.count == 3 && e.tree.children[2] == p(""))
        #expect(e.caretPosition == TextPosition(block: [2], offset: 0))
        e.checkConsistent()
    }

    // MARK: Dropping a dragged block

    @Test func droppingABlockMovesItBeforeOrAfterTheTarget() throws {
        let e = try Harness(doc(p("one"), p("two"), p("three")))
        let three = try #require(e.bridge.offset(for: TextPosition(block: [2], offset: 0)))
        #expect(e.view.blockDropTarget(characterIndex: three) == 2)          // start of "three": before it
        #expect(e.view.blockDropTarget(characterIndex: three + 5) == 3)      // its end: after it
        #expect(e.view.handleBlockDrop(from: 0, characterIndex: three + 5))
        #expect(e.tree == doc(p("two"), p("three"), p("one")))
        e.checkConsistent()
    }
}
