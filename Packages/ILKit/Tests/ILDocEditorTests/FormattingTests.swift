import AppKit
import ILCore
import ILMock
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// The toolbar, Format menu, links, images, block moves, selection text and comment highlights
/// against the Yjs editor (the document window's switch to `ILDocEditor`).
@MainActor
struct FormattingTests {

    // MARK: Toolbar actions and their state

    @Test func toolbarActionsRunTreeCommandsAndReportState() throws {
        let e = try Harness(doc(p("Title"), p("Body")))
        e.caret([0], 2)
        e.bridge.perform(.heading1)
        #expect(e.tree.children[0] == h(1, "Title"))
        #expect(e.bridge.isActive(.heading1) && !e.bridge.isActive(.heading2))
        e.bridge.perform(.heading1)                       // the same level again: back to a paragraph
        #expect(e.tree.children[0] == p("Title"))

        e.caret([1], 0)
        e.bridge.perform(.quote)
        #expect(e.tree.children[1] == quote(p("Body")))
        #expect(e.bridge.isActive(.quote))
        e.bridge.perform(.quote)
        #expect(e.tree.children[1] == p("Body"))

        e.bridge.perform(.taskList)
        #expect(e.tree.children[1] == tasks(task(false, p("Body"))))
        #expect(e.bridge.isActive(.taskList) && !e.bridge.isActive(.bulletList))
        e.bridge.perform(.quote)                          // inside a list the whole list is quoted
        #expect(e.tree.children[1] == quote(tasks(task(false, p("Body")))))
        e.bridge.perform(.quote)
        e.bridge.perform(.taskList)
        #expect(e.tree.children[1] == p("Body"))

        e.bridge.perform(.codeBlock)
        #expect(e.tree.children[1] == code("Body") && e.bridge.isActive(.codeBlock))
        e.bridge.perform(.codeBlock)
        #expect(e.tree.children[1] == p("Body"))

        e.select(from: ([1], 0), to: ([1], 4))
        e.bridge.perform(.bold)
        #expect(e.tree.children[1] == p(text("Body", bold)))
        #expect(e.bridge.isActive(.bold) && !e.bridge.isActive(.italic))
        e.bridge.perform(.strikethrough)
        #expect(e.tree.children[1] == p(text("Body", bold, PMMark(.strike))))

        e.caret([1], 4)
        e.bridge.perform(.rule)
        #expect(e.tree.children[2] == PMNode(.horizontalRule))
        e.bridge.perform(.table)
        #expect(e.tree.children.contains { $0.type == "table" })
        e.checkConsistent()
    }

    // MARK: Links

    @Test func linksAreSetEditedAndRemovedLikeTheWebsite() throws {
        let e = try Harness(doc(p("Read the guide today")))
        var requested = 0
        e.bridge.onRequestLink = { requested += 1 }
        e.bridge.perform(.link)
        #expect(requested == 1, "⌘K and the link button ask the host for a URL")

        e.select(from: ([0], 9), to: ([0], 14))       // "guide"
        e.bridge.setLink("https://interlinedlist.com/help")
        let link = EditorCommands.linkMark(href: "https://interlinedlist.com/help")
        #expect(e.tree == doc(p(text("Read the "), text("guide", link), text(" today"))))
        #expect(link.attrs?["target"] == "_blank" && link.attrs?["rel"] == "noopener noreferrer nofollow")
        #expect(link.attrs?["class"]?.isNull == true, "Tiptap stores its null attributes too")

        e.caret([0], 11)                               // inside the link: edit the whole run
        #expect(e.bridge.linkAtSelection() == "https://interlinedlist.com/help")
        #expect(e.bridge.isActive(.link))
        e.bridge.setLink("https://interlinedlist.com/help/docs")
        #expect(e.tree.children[0].children[1].marks == [EditorCommands.linkMark(href: "https://interlinedlist.com/help/docs")])
        #expect(e.tree.children[0].textContent == "Read the guide today")

        e.caret([0], 12)
        e.bridge.setLink(nil)                          // remove
        #expect(e.tree == doc(p("Read the guide today")))
        #expect(e.bridge.linkAtSelection() == nil)

        e.caret([0], 20)                               // no selection, no link: the URL is inserted
        e.type(" ")
        e.bridge.setLink("https://example.com")
        #expect(e.tree == doc(p(text("Read the guide today "), text("https://example.com", EditorCommands.linkMark(href: "https://example.com")))))
        e.checkConsistent()
    }

    // MARK: Images

    @Test func imagesAreInlineWithAltText() throws {
        let e = try Harness(doc(p("ab")))
        e.caret([0], 1)
        e.bridge.insertImage(src: "https://cdn.interlinedlist.com/x.png", alt: "A chart")
        let image = PMNode(type: "image", attrs: ["src": "https://cdn.interlinedlist.com/x.png", "alt": "A chart"])
        #expect(e.tree == doc(p(text("a"), image, text("b"))))
        #expect(e.caretPosition == TextPosition(block: [0], offset: 2))
        e.checkConsistent()
    }

    // MARK: Moving blocks

    @Test func blocksAndListItemsMoveUpAndDown() throws {
        let e = try Harness(doc(p("one"), p("two"), ul(li(p("a")), li(p("b"))), p("three")))
        e.caret([1], 1)
        #expect(e.bridge.moveBlock(up: true))
        #expect(e.tree.children.map(\.textContent) == ["two", "one", "ab", "three"])
        #expect(e.caretPosition == TextPosition(block: [0], offset: 1), "the caret moves with its block")
        #expect(!e.bridge.moveBlock(up: true), "already first")

        e.caret([2, 1, 0], 0)                          // a list item moves within its list
        #expect(e.bridge.moveBlock(up: true))
        #expect(e.tree.children[2] == ul(li(p("b")), li(p("a"))))

        #expect(e.bridge.moveTopBlock(from: 3, to: 0))  // drag "three" to the top
        #expect(e.tree.children.map(\.textContent) == ["three", "two", "one", "ba"])
        #expect(e.bridge.moveTopBlock(from: 0, to: 4))  // and to the end
        #expect(e.tree.children.map(\.textContent) == ["two", "one", "ba", "three"])
        #expect(!e.bridge.moveTopBlock(from: 1, to: 2), "dropping a block on itself does nothing")

        e.document.undo()
        #expect(e.tree.children.map(\.textContent) == ["three", "two", "one", "ba"], "each move is one undo step")
        e.checkConsistent()
    }

    // MARK: Selection text

    @Test func selectionAsPlainTextAndMarkdown() throws {
        let e = try Harness(doc(h(2, "Plan"), p(text("Ship "), text("it", bold)), ul(li(p("one")), li(p("two"))), p("end")))
        e.select(from: ([1], 2), to: ([2, 1, 0], 2))
        #expect(e.bridge.selectedPlainText == "ip it\none\ntw")
        #expect(e.bridge.selectedMarkdown == "ip **it**\n\n- one\n- tw")
        e.select(from: ([0], 0), to: ([0], 4))
        #expect(e.bridge.selectedMarkdown == "## Plan")
        #expect(e.bridge.markdown.hasPrefix("## Plan\n\nShip **it**"))
        e.caret([3], 1)
        #expect(e.bridge.selectedMarkdown.isEmpty)
    }

    // MARK: Comment highlights

    @Test func commentQuotesHighlightTheirFirstMatchAndFollowEdits() throws {
        let e = try Harness(doc(p("Alpha beta gamma"), p("beta again")))
        e.bridge.setCommentQuotes([(id: "c1", quote: "beta"), (id: "c2", quote: "gone"), (id: "c3", quote: "gamma\nbeta")])
        #expect(e.bridge.highlightedComments.map(\.id) == ["c1", "c3"], "a quote that's no longer there isn't highlighted")
        #expect(e.bridge.highlightedComments.first?.range == NSRange(location: 6, length: 4), "the first exact match")
        e.caret([0], 0)
        e.type("An ")
        #expect(e.bridge.highlightedComments.first?.range == NSRange(location: 9, length: 4), "highlights follow typing")
        #expect(e.bridge.comment(atCharacterIndex: 10) == "c1")
        #expect(e.bridge.comment(atCharacterIndex: 2) == nil)
        e.select(from: ([0], 9), to: ([0], 13))
        e.type("BETA")
        #expect(e.bridge.highlightedComments.first?.range == NSRange(location: 20, length: 4), "the next match once the first is edited")
    }

    // MARK: A version restore reaches an open editor

    @Test func restoringAVersionArrivesAsALiveUpdate() async throws {
        let mock = MockInterlinedList()
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let s = try #require(manager.active)
        let created = try await s.documents.create(title: "Restore me", markdown: "First draft")
        let named = try await s.documents.saveVersion(created.id, label: "Draft")
        let sync = YjsDocumentSync(session: s, documentID: created.id, clientID: 40, batchInterval: .milliseconds(20))
        let bridge = try DocumentModelBridge(document: try await sync.open())
        bridge.select(NSRange(location: 11, length: 0))
        bridge.textView.insertText(" and more", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(80))
        #expect(try await s.documents.document(created.id).markdown?.hasPrefix("First draft and more") == true)

        #expect(try await s.documents.restoreVersion(created.id, versionID: named.id))
        var restored = false
        for _ in 0..<50 where !restored {
            try await Task.sleep(for: .milliseconds(20))
            restored = bridge.tree == doc(p("First draft"))
        }
        #expect(restored, "the server's rewrite comes through doc.update and merges into the open editor")
        #expect(sync.reloads == 0)
        await sync.close()
    }
}
