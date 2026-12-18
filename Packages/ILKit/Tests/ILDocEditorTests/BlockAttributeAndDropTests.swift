import AppKit
import ILCore
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// The code block language picker, ordered-list start numbers, and drops of messages, rows and
/// lists onto a document (Send to… with the document preselected).
@MainActor
struct BlockAttributeAndDropTests {
    func olist(start: Int, _ items: PMNode...) -> PMNode { PMNode(.orderedList, attrs: ["start": .number(Double(start))], items) }

    func inWindow(_ e: Harness) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.documentView = e.view
        window.contentView = scroll
        e.view.textLayoutManager.map { $0.ensureLayout(for: $0.documentRange) }
        return window
    }

    // MARK: Code block language

    @Test func codeBlockLanguageIsSetFromThePickerAndTheMenu() throws {
        let e = try Harness(doc(p("intro"), code("let x = 1")))
        let window = inWindow(e)
        e.caret([0], 1)
        #expect(e.bridge.codeBlockLanguage == nil)
        #expect(!e.bridge.setCodeBlockLanguage("swift"), "not in a code block")
        e.caret([1], 3)
        #expect(e.bridge.codeBlockLanguage == "")
        let picker = try #require(e.view.subviews.compactMap { $0 as? CodeLanguagePicker }.first)
        #expect(!picker.isHidden)
        #expect(picker.titleOfSelectedItem == "Plain Text")
        picker.selectItem(withTitle: "Swift")
        _ = picker.target?.perform(picker.action, with: picker)
        #expect(e.tree.children[1] == PMNode(.codeBlock, attrs: ["language": "swift"], [.text("let x = 1")]))
        #expect(e.bridge.codeBlockLanguage == "swift")
        #expect(e.bridge.selectedRange.location == e.bridge.offset(for: TextPosition(block: [1], offset: 3)), "the caret stays")
        e.checkConsistent()
        // The context menu offers the same list, with the current language ticked.
        let menu = NSMenu()
        e.bridge.addBlockMenuItems(to: menu, at: e.bridge.selectedRange.location)
        let languages = try #require(menu.items.first { $0.title == "Code Language" }?.submenu)
        #expect(languages.items.first { $0.state == .on }?.title == "Swift")
        let python = try #require(languages.items.first { $0.title == "Python" })
        _ = (python.target as? NSObject)?.perform(python.action, with: python)
        #expect(e.tree.children[1].attrs?["language"] == "python")
        // Plain Text removes the attribute (as the website stores it: no language).
        #expect(e.bridge.setCodeBlockLanguage(""))
        #expect(e.tree.children[1].attrs == nil)
        // Leaving the block hides the picker.
        e.caret([0], 0)
        #expect(picker.isHidden)
        _ = window
    }

    @Test func aLanguageTheWebsiteSetThatIsntListedIsShownAsIs() throws {
        let e = try Harness(doc(PMNode(.codeBlock, attrs: ["language": "elixir"], [.text("IO.puts 1")])))
        _ = inWindow(e)
        e.caret([0], 1)
        let picker = try #require(e.view.subviews.compactMap { $0 as? CodeLanguagePicker }.first)
        #expect(picker.titleOfSelectedItem == "elixir")
    }

    // MARK: Ordered list start

    @Test func orderedListStartNumbers() throws {
        let e = try Harness(doc(olist(start: 1, li(p("one")), li(p("two")), li(p("three")))))
        e.caret([0, 1, 0], 1)
        #expect(e.bridge.orderedListStart == 1)
        #expect(e.bridge.setOrderedListStart(5))
        #expect(e.tree.children[0].attrs?["start"] == 5)
        #expect(e.bridge.orderedListStart == 5)
        // The drawn numbers follow.
        let lineStart = try #require(e.bridge.offset(for: TextPosition(block: [0, 2, 0], offset: 0)))
        let decoration = e.bridge.storage.attribute(.ilDecoration, at: lineStart, effectiveRange: nil) as? LineDecoration
        #expect(decoration?.marker == .ordered("7."))
        e.checkConsistent()
        // A click on a number asks the host (here a hook that answers 0).
        var asked: Int?
        e.bridge.onRequestListStart = { current, set in asked = current; set(0) }
        #expect(e.bridge.requestListStart(atCharacterIndex: lineStart))
        #expect(asked == 5)
        #expect(e.tree.children[0].attrs?["start"] == 0)
        // The context menu has Start Numbering At….
        let menu = NSMenu()
        e.bridge.addBlockMenuItems(to: menu, at: lineStart)
        #expect(menu.items.contains { $0.title == "Start Numbering At…" })
        // Outside an ordered list there's nothing to renumber.
        let bullets = try Harness(doc(ul(li(p("x")))))
        bullets.caret([0, 0, 0], 0)
        #expect(bullets.bridge.orderedListStart == nil && !bullets.bridge.setOrderedListStart(3))
    }

    @Test func theInnermostOrderedListIsRenumbered() throws {
        let e = try Harness(doc(olist(start: 1, li(p("a"), olist(start: 1, li(p("a.1")))))))
        e.caret([0, 0, 1, 0, 0], 1)
        #expect(e.bridge.setOrderedListStart(4))
        #expect(e.tree.children[0].attrs?["start"] == 1)
        #expect(e.tree[path: [0, 0, 1]]?.attrs?["start"] == 4)
    }

    // MARK: Drops of messages, rows and lists

    @Test func droppedMessagesStartSendToAfterTheHeadingAbove() throws {
        let e = try Harness(doc(p("Intro"), h(2, "Reading"), p("Some text"), h(2, "Later"), p("End"),
                                table(row(cell("a"), cell("b")))))
        var dropped: [(items: [SendDragItem], heading: String?)] = []
        #expect(e.view.acceptableDragTypes.contains(.ilSendItem))
        #expect(!e.bridge.dropSendItems([.message("m1")], atCharacterIndex: 0), "no host: not accepted")
        e.bridge.onSendItemsDropped = { dropped.append(($0, $1)) }
        let inText = try #require(e.bridge.offset(for: TextPosition(block: [2], offset: 3)))
        #expect(e.bridge.dropSendItems([.message("m1"), .message("m2")], atCharacterIndex: inText))
        #expect(dropped.last?.heading == "Reading")
        #expect(dropped.last.flatMap { SendDragItem.source(merging: $0.items) } == .messages(["m1", "m2"]))
        #expect(e.bridge.dropSendItems([.list("l1")], atCharacterIndex: 0))
        #expect(dropped.last?.heading == nil, "above every heading: at the end")
        // Dropped on a table cell: the document's handler, with the heading above the table.
        let cellEditor = try #require(e.bridge.attachments.table(atTop: 5)?.editor(row: 0, column: 1))
        #expect(cellEditor.sendDropHandler != nil)
        #expect(cellEditor.dropSendItems([.row("r1", listID: "l1")], atCharacterIndex: 0))
        #expect(dropped.last?.heading == "Later")
        #expect(dropped.last.flatMap { SendDragItem.source(merging: $0.items) } == .rows(listID: "l1", ids: ["r1"]))
        // Into a document is always a valid destination for these sources.
        #expect(SendSource.lists(["l1"]).canDrop(into: .intoDocument(id: "d1", afterHeading: "Later")))
    }
}
