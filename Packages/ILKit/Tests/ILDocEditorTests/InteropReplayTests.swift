import AppKit
import Foundation
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Writes a Mac editing session (made through the text view) for `docs/spikes/s1/replay.mjs`,
/// which replays it in the real Yjs + y-prosemirror and diffs the result. Runs only with
/// `IL_D22_INTEROP_DIR` set (docs/spikes/s1/run-d22-replay.sh).
@MainActor
struct InteropReplayTests {
    nonisolated static let outDir = ProcessInfo.processInfo.environment["IL_D22_INTEROP_DIR"]

    nonisolated static var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ILDocModelTests/Fixtures")
    }

    func write(_ data: Data, _ name: String) throws {
        guard let dir = Self.outDir else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    func writeTree(_ tree: PMNode, _ name: String) throws { try write(tree.jsonData(), name) }

    /// The path of the textblock whose text contains `needle`.
    func find(_ e: Harness, _ needle: String) throws -> [Int] {
        func walk(_ node: PMNode, _ path: [Int]) -> [Int]? {
            if node.isTextblock { return node.textContent.contains(needle) ? path : nil }
            for (i, child) in node.children.enumerated() { if let found = walk(child, path + [i]) { return found } }
            return nil
        }
        return try #require(walk(e.tree, []), "no block containing \(needle)")
    }

    @Test(.enabled(if: outDir != nil))
    func macSessionForYjsReplay() throws {
        let base = try Data(contentsOf: Self.fixtures.appendingPathComponent("base.bin"))
        let web = try Data(contentsOf: Self.fixtures.appendingPathComponent("js-concurrent.bin"))
        let e = try Harness(state: base, clientID: 3)
        var all: [Data] = []
        func take() { all += e.takeUpdates() }

        // Typing, marks and block types.
        e.caret(try find(e, "Spike S-1 fixture"), 0)
        e.type("Mac: ")
        e.caret(try find(e, "Lists"), 2)
        e.bridge.setHeading(2)
        e.caret(try find(e, "Emoji"), 0)
        e.bridge.toggleMark(italic)
        e.type("typed in italics ")
        take()

        // Lists: Return, Tab, Shift-Tab, Backspace join, task toggle.
        let bullet = try find(e, "First bullet")
        e.caret(bullet, e.tree[path: bullet]?.inlineLength ?? 0)
        e.enter(); e.type("Mac bullet"); e.tab(); e.enter(); e.type("Mac sibling"); e.shiftTab()
        let task = try find(e, "Open task")
        e.bridge.toggleTask(atCharacterIndex: try #require(e.bridge.offset(for: TextPosition(block: task, offset: 0))))
        let second = try find(e, "Second bullet")
        e.caret(second, 0)
        e.backspace()
        take()

        // The website's concurrent edits arrive mid-session.
        try e.receive([web])

        // Selection across blocks, paste into a list, IME, embed, rule.
        let a = try find(e, "Quoted"), b = try find(e, "let x")
        e.select(from: (a, 2), to: (b, 3))
        e.type("<joined>")
        let numbered = try find(e, "Fourth")
        e.caret(numbered, 0)
        e.bridge.paste("pasted one\npasted two\n")
        let none = NSRange(location: NSNotFound, length: 0)
        e.caret(try find(e, "Mac: "), 0)
        e.view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        e.view.insertText("日本", replacementRange: none)
        e.caret(try find(e, "Mac: "), 0)
        e.bridge.insertEmbed(url: "https://interlinedlist.com/docs/d_01J", label: "A document")
        e.bridge.insertBlock(PMNode(.horizontalRule))
        take()

        // Tables: cell typing, add a row and a column.
        let tableIndex = try #require(e.tree.children.firstIndex { $0.type == "table" })
        let t = try #require(e.bridge.attachments.table(atTop: tableIndex))
        let c = try #require(t.editor(row: 1, column: 1))
        c.select(NSRange(location: 0, length: 0))
        c.textView.insertText("cell ", replacementRange: none)
        t.insertRow(at: t.rowCount)
        t.insertColumn(at: 1)
        let newCell = try #require(t.editor(row: t.rowCount - 1, column: 1))
        newCell.textView.insertText("new cell", replacementRange: none)
        take()

        // Tables to production: merged cells, a column width, the header column.
        t.selectCells(from: (t.rowCount - 1, 0), to: (t.rowCount - 1, 1))
        #expect(t.mergeSelectedCells())
        #expect(t.setColumnWidth(0, to: 150))
        #expect(t.toggleHeaderColumn())
        take()

        // Phase 3 editor features: Markdown shortcuts, a link, rich paste, a slash embed, a block
        // move, an image, a quote toggle and a Writing Tools-style rewrite of two lines.
        let end = e.tree.children.count - 1
        e.caret([end], e.tree.children[end].inlineLength)
        e.enter()
        for key in ["#", "#", " "] { e.type(key) }
        e.type("Shortcuts")
        e.enter()
        for key in ["3", ".", " "] { e.type(key) }
        e.type("third")
        e.enter(); e.enter()
        for key in "```swift ".map(String.init) { e.type(key) }
        e.type("let y = 2")
        e.enter(); e.enter(); e.enter()
        for key in "a **strong** word".map(String.init) { e.type(key) }
        let word = try find(e, "a strong word")
        e.select(from: (word, 9), to: (word, 13))
        e.bridge.setLink("https://interlinedlist.com/help")
        e.caret(word, 13)
        e.bridge.pasteBlocks(HTMLImporter.blocks(fromHTML: "<h3>Pasted</h3><ul data-type=\"taskList\"><li data-type=\"taskItem\" data-checked=\"true\"><p>done</p></li></ul><p><em>tail</em></p>"))
        e.bridge.embeds = FakeEmbeds()
        e.enter()
        e.bridge.replaceParagraphWithEmbed(at: try #require(e.caretPosition).block, url: "https://interlinedlist.com/lists/l_9", label: "A list")
        e.bridge.moveTopBlock(from: e.tree.children.count - 1, to: 0)
        e.caret(try find(e, "Shortcuts"), 0)
        e.bridge.insertImage(src: "https://cdn.interlinedlist.com/b.png", alt: "Chart")
        e.bridge.toggleBlockquote()
        let shortcuts = try find(e, "Shortcuts"), third = try find(e, "third")
        let from = try #require(e.bridge.offset(for: TextPosition(block: shortcuts, offset: 0)))
        let to = try #require(e.bridge.offset(for: TextPosition(block: third, offset: 5)))
        e.view.insertText("\u{FFFC}Shortcut keys\nthird item", replacementRange: NSRange(location: from, length: to - from))
        take()

        // Block attributes: a code block's language and an ordered list's start.
        e.caret(try find(e, "let y = 2"), 2)
        #expect(e.bridge.setCodeBlockLanguage("python"))
        e.caret(try find(e, "third item"), 1)
        #expect(e.bridge.setOrderedListStart(10))
        take()

        // Undo the last step, then random editing through the view.
        e.bridge.undo()
        var rng = SplitMix(seed: 2026)
        for _ in 0..<150 { e.randomEdit(&rng) }
        take()
        e.checkConsistent()

        for (i, update) in all.enumerated() { try write(update, String(format: "d22-mac-update-%03d.bin", i)) }
        try writeTree(e.tree, "d22-mac-final.json")
        try write(e.document.yrs.encodeStateAsUpdate(), "d22-mac-state.bin")
        print("D-22 replay: wrote \(all.count) Mac updates")
    }

    /// Two Macs editing concurrently through their views (the convergence fuzz), saved for Yjs.
    @Test(.enabled(if: outDir != nil), arguments: [11, 12, 13, 14, 15])
    func twoEditorFuzzForYjsReplay(seed: UInt64) throws {
        let base = try Data(contentsOf: Self.fixtures.appendingPathComponent("base.bin"))
        let a = try Harness(state: base, clientID: 3)
        let b = try Harness(state: base, clientID: 4)
        var rng = SplitMix(seed: seed)
        var toA: [Data] = [], toB: [Data] = []
        for _ in 0..<200 {
            (rng.next() % 2 == 0 ? a : b).randomEdit(&rng)
            toB += a.takeUpdates(); toA += b.takeUpdates()
            if rng.next() % 4 == 0 { try a.receive(toA); toA = [] }
            if rng.next() % 4 == 0 { try b.receive(toB); toB = [] }
        }
        try a.receive(toA + b.takeUpdates()); try b.receive(toB + a.takeUpdates())
        #expect(a.tree == b.tree)
        a.checkConsistent(); b.checkConsistent()
        try write(a.document.yrs.encodeStateAsUpdate(), "d22-fuzz-\(seed)-state.bin")
        try writeTree(a.tree, "d22-fuzz-\(seed).json")
    }
}
