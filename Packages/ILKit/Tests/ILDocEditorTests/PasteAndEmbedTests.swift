import AppKit
import ILCore
import ILMock
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// A provider with fixed cards, results and content, counting what it was asked.
@MainActor
final class FakeEmbeds: EmbedProvider {
    var cards: [String: EmbedCard] = [:]
    var results: [EmbedSuggestion] = []
    var contents: [String: [PMNode]] = [:]
    var opened: [String] = []
    var searches: [(EmbedKind, String)] = []

    func card(for url: String) async -> EmbedCard? { cards[url] }
    func open(url: String) { opened.append(url) }
    func search(_ kind: EmbedKind, query: String) async -> [EmbedSuggestion] {
        searches.append((kind, query))
        return results.filter { $0.kind == kind && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }
    func content(for url: String) async -> [PMNode]? { contents[url] }
}

func pasteboard() -> NSPasteboard { NSPasteboard(name: .init("il.tests.\(UUID().uuidString)")) }

@MainActor
struct PasteAndEmbedTests {

    // MARK: HTML → nodes

    @Test func htmlFromTheWebAndOfficeAppsKeepsItsStructure() {
        let html = """
        <meta charset="utf-8"><h2>Plan</h2>
        <p>Ship <strong>it</strong> with <a href="https://interlinedlist.com/help">help</a>,
           <span style="font-weight:700">bold span</span> and <span style="font-style:italic">slanted</span>.</p>
        <ul><li>one<ul><li>nested</li></ul></li><li><s>two</s></li></ul>
        <ol start="3"><li><p>three</p></li></ol>
        <ul class="contains-task-list"><li><input type="checkbox" checked> done</li><li><input type="checkbox"> open</li></ul>
        <blockquote><p>quoted</p></blockquote>
        <pre><code class="language-swift">let x = 1
        print(x)</code></pre>
        <hr><p>line<br>break <code>code</code></p>
        <table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td><em>2</em></td></tr></table>
        <script>alert(1)</script>
        """
        let blocks = HTMLImporter.blocks(fromHTML: html)
        let link = EditorCommands.linkMark(href: "https://interlinedlist.com/help")
        #expect(blocks[0] == h(2, "Plan"))
        #expect(blocks[1] == p(text("Ship "), text("it", bold), text(" with "), text("help", link), text(", "),
                               text("bold span", bold), text(" and "), text("slanted", italic), text(".")))
        #expect(blocks[2] == ul(li(p("one"), ul(li(p("nested")))), li(p(text("two", PMMark(.strike))))))
        #expect(blocks[3] == PMNode(.orderedList, attrs: ["start": 3], [li(p("three"))]))
        #expect(blocks[4] == tasks(task(true, p("done")), task(false, p("open"))))
        #expect(blocks[5] == quote(p("quoted")))
        #expect(blocks[6] == PMNode(.codeBlock, attrs: ["language": "swift"], [.text("let x = 1\nprint(x)")]))
        #expect(blocks[7] == PMNode(.horizontalRule))
        #expect(blocks[8] == p(text("line"), PMNode(.hardBreak), text("break "), text("code", PMMark(.code))))
        #expect(blocks[9] == table(row(cell("A", header: true), cell("B", header: true)), row(cell("1"), PMNode(type: "tableCell", attrs: ["colspan": 1, "rowspan": 1], content: [p(text("2", italic))]))))
        #expect(blocks.count == 10, "scripts are dropped")
    }

    @Test func googleDocsBoldWrapperIsNotBold() {
        let html = #"<b style="font-weight:normal;" id="docs-internal-guid-1"><p><span style="font-weight:700">Title</span><span style="font-weight:400"> body</span></p></b>"#
        #expect(HTMLImporter.blocks(fromHTML: html) == [p(text("Title", bold), text(" body"))])
    }

    @Test func ownHTMLRoundTripsIncludingEmbedsAndTasks() {
        let blocks = [h(1, "T"), tasks(task(true, p("a"))), embed("https://interlinedlist.com/lists/l_1", "Reading log"),
                      p(text("x", bold, italic))]
        #expect(HTMLImporter.blocks(fromHTML: HTMLSerializer.html(blocks)) == blocks)
    }

    @Test func rtfListsAndMarks() throws {
        let rtf = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 13)
        rtf.append(NSAttributedString(string: "Plain and ", attributes: [.font: body]))
        rtf.append(NSAttributedString(string: "bold", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]))
        rtf.append(NSAttributedString(string: "\n", attributes: [.font: body]))
        let list = NSTextList(markerFormat: .disc, options: 0)
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        for item in ["first", "second"] {
            rtf.append(NSAttributedString(string: "\t•\t\(item)\n", attributes: [.font: body, .paragraphStyle: style]))
        }
        rtf.append(NSAttributedString(string: "let x", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]))
        let data = try #require(rtf.rtf(from: NSRange(location: 0, length: rtf.length), documentAttributes: [:]))
        let blocks = AttributedImporter.blocks(fromRTF: data)
        #expect(blocks == [p(text("Plain and "), text("bold", bold)), ul(li(p("first")), li(p("second"))), code("let x")])
    }

    // MARK: Inserting a fragment

    @Test func pastingBlocksSplitsTheParagraphAroundThem() throws {
        let e = try Harness(doc(p("Hello world")))
        e.caret([0], 6)
        e.bridge.pasteBlocks([p("big "), h(2, "Heading"), p("and")])
        #expect(e.tree == doc(p("Hello big "), h(2, "Heading"), p("andworld")))
        #expect(e.caretPosition == TextPosition(block: [2], offset: 3), "the caret ends after the pasted content")
        e.checkConsistent()

        e.caret([2], 0)
        e.bridge.pasteBlocks([p(text("one", bold))])           // one paragraph: inline, marks kept
        #expect(e.tree.children[2] == p(text("one", bold), text("andworld")))

        e.caret([0], 0)
        e.bridge.pasteBlocks([PMNode(.horizontalRule), quote(p("q"))])
        #expect(Array(e.tree.children.prefix(3)) == [PMNode(.horizontalRule), quote(p("q")), p("Hello big ")])
        e.checkConsistent()
    }

    @Test func pastingAListIntoAListAddsItems() throws {
        let e = try Harness(doc(ul(li(p("one")), li(p("four")))))
        e.caret([0, 0, 0], 3)
        e.bridge.pasteBlocks([ul(li(p("two")), li(p("three")))])
        #expect(e.tree == doc(ul(li(p("one")), li(p("two")), li(p("three")), li(p("four")))))
        #expect(e.caretPosition == TextPosition(block: [0, 2, 0], offset: 5))
        e.checkConsistent()
    }

    @Test func copyAndPasteThroughThePasteboard() throws {
        let e = try Harness(doc(h(1, "Title"), p(text("Some "), text("bold", bold)), tasks(task(true, p("done"))), p("end")))
        let board = pasteboard()
        e.select(from: ([1], 0), to: ([2, 0, 0], 4))
        #expect(e.bridge.writeSelection(to: board))
        #expect(board.string(forType: .string) == "Some bold\ndone")
        #expect(board.string(forType: .html)?.contains("<strong>bold</strong>") == true)
        e.caret([3], 3)
        e.bridge.paste(from: board)
        #expect(e.tree.children.suffix(3) == [p(text("endSome "), text("bold", bold)), tasks(task(true, p("done"))), p("")]
                || e.tree.children.suffix(2) == [p(text("endSome "), text("bold", bold)), tasks(task(true, p("done")))])
        e.caret([0], 5)
        e.bridge.paste(from: board, plain: true)               // Paste and Match Style: text, lines as blocks
        #expect(e.tree.children[0] == h(1, "TitleSome bold"))
        #expect(e.tree.children[1] == p("done"))
        e.checkConsistent()
    }

    @Test func htmlOnThePasteboardIsPreferredOverPlainText() throws {
        let e = try Harness(doc(p("")))
        let board = pasteboard()
        board.clearContents()
        board.setString("<ul><li>a</li><li>b</li></ul>", forType: .html)
        board.setString("a\nb", forType: .string)
        e.caret([0], 0)
        e.view.readSelection(from: board, type: .html)          // a drop goes the same way
        #expect(e.tree.children[0] == ul(li(p("a")), li(p("b"))))
        e.checkConsistent()
    }

    // MARK: Pasting a link

    @Test func pastingALinkOffersEmbedInsertContentOrKeepLink() async throws {
        let url = "https://interlinedlist.com/docs/d_9"
        for choice in [LinkPasteChoice.embed, .keepLink, .insertContent] {
            let e = try Harness(doc(p("See "), p("")))
            let embeds = FakeEmbeds()
            embeds.contents[url] = [h(2, "Linked"), p("Its text")]
            e.bridge.embeds = embeds
            var asked: [String] = []
            e.bridge.linkPasteChooser = { _, pasted in asked.append(pasted); return choice }
            e.caret([1], 0)
            e.bridge.pasteText(url + "\n")
            #expect(asked == [url])
            switch choice {
            case .embed:
                #expect(e.tree == doc(p("See "), PMNode(.ilEmbed, attrs: ["url": .string(url)]), p("")))
            case .keepLink:
                #expect(e.tree == doc(p("See "), p(text(url, EditorCommands.linkMark(href: url)))))
            case .insertContent:
                for _ in 0..<20 where e.tree.children.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
                #expect(e.tree == doc(p("See "), h(2, "Linked"), p("Its text")))
            }
            e.checkConsistent()
        }
        // Not an InterlinedList item, or no provider: plain paste.
        let e = try Harness(doc(p("")))
        e.bridge.embeds = FakeEmbeds()
        e.bridge.linkPasteChooser = { _, _ in Issue.record("not asked for other links"); return .embed }
        e.caret([0], 0)
        e.bridge.pasteText("https://example.com/page")
        #expect(e.tree == doc(p("https://example.com/page")))
    }

    // MARK: Live embed cards

    @Test func embedCardsLoadThroughTheProviderAndOpenMoveRemove() async throws {
        let url = "https://interlinedlist.com/lists/l_1"
        let e = try Harness(doc(p("a"), embed(url, "Reading log"), p("b")))
        let embeds = FakeEmbeds()
        embeds.cards[url] = EmbedCard(kind: .list, title: "Reading log", subtitle: "12 rows")
        e.bridge.embeds = embeds
        try e.bridge.reload()
        let at = try #require(e.bridge.offset(forTopBlock: 1))
        let attachment = try #require(e.bridge.storage.attribute(.attachment, at: at, effectiveRange: nil) as? EmbedAttachment)
        let card = try #require(attachment.makeView() as? EmbedCardView)
        for _ in 0..<20 where card.card == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(card.card?.subtitle == "12 rows")
        #expect(card.accessibilityLabel() == "Embedded List: Reading log")
        #expect(card.accessibilityPerformPress())
        #expect(embeds.opened == [url])

        card.moveEmbedUp()
        #expect(e.tree == doc(embed(url, "Reading log"), p("a"), p("b")))
        let moved = try #require(e.bridge.storage.attribute(.attachment, at: 0, effectiveRange: nil) as? EmbedAttachment)
        let movedCard = try #require(moved.makeView() as? EmbedCardView)
        movedCard.remove()
        #expect(e.tree == doc(p("a"), p("b")))
        e.checkConsistent()
    }

    @Test func sessionProviderLoadsCardsSearchesAndInsertsContent() async throws {
        let mock = MockInterlinedList()
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let session = try #require(manager.active)
        var opened: [AppRoute] = []
        let provider = SessionEmbedProvider(session: session) { opened.append($0) }

        let found = await provider.search(.message, query: "moth")
        let moth = try #require(found.first)
        #expect(moth.subtitle == "@grace")
        let message = try #require(await provider.card(for: moth.url))
        #expect(message.kind == .message && message.title.contains("@grace") && message.subtitle.contains("moth"))
        #expect(await provider.content(for: moth.url)?.first?.textContent.hasPrefix("Debugging tip") == true)
        let lists = await provider.search(.list, query: "")
        let reading = try #require(lists.first { $0.title == "Reading log" })
        let listCard = try #require(await provider.card(for: reading.url))
        #expect(listCard.kind == .list && listCard.title == "Reading log")
        let docs = await provider.search(.document, query: "Engine")
        let engine = try #require(docs.first { $0.title == "Engine design" })
        #expect(engine.title == "Engine design")
        #expect(await provider.card(for: engine.url)?.title == "Engine design")
        #expect(await provider.card(for: "https://interlinedlist.com/docs/nope") == nil)
        let content = try #require(await provider.content(for: engine.url))
        #expect(content.first?.textContent == "Engine design")
        provider.open(url: engine.url)
        #expect(opened.count == 1)
    }
}
