import Foundation
import Testing
@testable import ILDocModel

/// Each local edit is one transaction whose update, applied to another replica, gives the
/// same tree.
struct EditTests {
    let local: YrsDocument
    let remote: YrsDocument

    init() throws {
        local = try YrsDocument(state: Fixture.data("base.bin"), clientID: ClientID.mac)
        remote = try YrsDocument(state: Fixture.data("base.bin"), clientID: ClientID.otherMac)
    }

    private func sync(_ update: Data?) throws -> PMNode {
        let update = try #require(update)
        try remote.apply(update: update)
        let tree = try local.prosemirrorJSON()
        #expect(try remote.prosemirrorJSON() == tree)
        return tree
    }

    @Test func insertAndDeleteText() throws {
        var tree = try sync(try local.insertText("Hello ", at: TextPosition(block: [0], offset: 0), marks: []))
        #expect(tree[path: [0]]?.textContent == "Hello Spike S-1 fixture")
        tree = try sync(try local.deleteText(in: [0], from: 0, length: 6))
        #expect(tree[path: [0]]?.textContent == "Spike S-1 fixture")
    }

    @Test func typingAfterBoldIsNotBoldUnlessAsked() throws {
        // Paragraph 1: "Plain, " + "bold"(b) + ", " … ; offset 11 is right after "bold".
        var tree = try sync(try local.insertText("X", at: TextPosition(block: [1], offset: 11), marks: []))
        #expect(tree[path: [1]]?.children[1] == text("bold", bold))
        #expect(tree[path: [1]]?.children[2] == text("X, "))
        tree = try sync(try local.insertText("Y", at: TextPosition(block: [1], offset: 11), marks: [bold]))
        #expect(tree[path: [1]]?.children[1] == text("boldY", bold))
    }

    @Test func utf16OffsetsMatchJavaScript() throws {
        // "Emoji 👩‍💻" is 11 UTF-16 units in JS ("👩‍💻" is 5).
        let tree = try sync(try local.insertText("|", at: TextPosition(block: [12], offset: 11), marks: []))
        #expect(tree[path: [12]]?.textContent == "Emoji 👩‍💻| and é, then 𝄞 end.")
    }

    @Test func deleteAcrossAHardBreak() throws {
        // "Line one" + hardBreak + "line two…": delete "one" + break + "line ".
        let tree = try sync(try local.deleteText(in: [2], from: 5, length: 3 + 1 + 5))
        #expect(tree[path: [2]]?.children.first == text("Line two with an image "))
    }

    @Test func toggleMarkOnAndOff() throws {
        var tree = try sync(try local.toggleMark(bold, in: [0], from: 0, length: 5))
        #expect(tree[path: [0]]?.children.first == text("Spike", bold))
        tree = try sync(try local.toggleMark(bold, in: [0], from: 0, length: 5))
        #expect(tree[path: [0]]?.children == [text("Spike S-1 fixture")])
    }

    @Test func codeMarkExcludesOtherMarks() throws {
        // "both" (bold+italic) is at offset 49..<53 of paragraph 1.
        let p1 = try #require(try local.prosemirrorJSON()[path: [1]])
        let start = p1.children.prefix { $0.text != "both" }.reduce(0) { $0 + $1.inlineSize }
        let tree = try sync(try local.toggleMark(PMMark(.code), in: [1], from: start, length: 4))
        #expect(tree[path: [1]]?.children.contains(text("both", PMMark(.code))) == true)
    }

    @Test func linkMarkKeepsItsAttributes() throws {
        let link = PMMark(.link, attrs: DocSchema.Mark.link.defaultAttrs.merging(["href": "https://example.com"]) { $1 })
        let tree = try sync(try local.toggleMark(link, in: [0], from: 6, length: 3))
        #expect(tree[path: [0]]?.children[1] == text("S-1", link))
    }

    @Test func headingLevelAndBlockType() throws {
        var tree = try sync(try local.setHeading(level: 2, at: [3]))
        #expect(tree[path: [3]] == PMNode(.heading, attrs: ["level": 2], [text("Lists")]))
        tree = try sync(try local.setHeading(level: nil, at: [3]))
        #expect(tree[path: [3]] == paragraph(text("Lists")))
        tree = try sync(try local.setHeading(level: 1, at: [1]))
        #expect(tree[path: [1]]?.type == "heading")
        #expect(tree[path: [1]]?.children.contains(text("both", bold, italic)) == true)
    }

    @Test func toggleTaskItem() throws {
        var tree = try sync(try local.toggleTaskItem(at: [6, 0]))
        #expect(tree[path: [6, 0]]?.attrs?["checked"] == true)
        tree = try sync(try local.toggleTaskItem(at: [6, 0]))
        #expect(tree[path: [6, 0]]?.attrs?["checked"] == false)
        #expect(throws: YrsError.self) { try local.toggleTaskItem(at: [6]) }
    }

    @Test func insertEmbedRoundTrip() throws {
        let tree = try sync(try local.insertEmbed(url: "https://interlinedlist.com/d/doc_9", label: "Spec", at: [1]))
        let embed = PMNode(.ilEmbed, attrs: ["url": "https://interlinedlist.com/d/doc_9", "label": "Spec"])
        #expect(tree[path: [1]] == embed)
        // Through the buffer and back, and into Markdown.
        let (buffer, layout) = BlockRenderer.render(tree)
        #expect(BlockRenderer.parse(buffer) == tree)
        #expect(layout.lines[1].path == [1] && !layout.lines[1].isTextblock)
        #expect(MarkdownSerializer.markdown(tree).contains("[Spec](https://interlinedlist.com/d/doc_9 \"il-embed\")"))
        // And it survives a full state encode → decode.
        let reloaded = try YrsDocument(state: local.encodeStateAsUpdate())
        #expect(try reloaded.prosemirrorJSON()[path: [1]] == embed)
        let deleted = try sync(try local.deleteBlock(at: [1]))
        #expect(try deleted == Fixture.tree("base.json"))
    }

    @Test func splitBlockLikeReturn() throws {
        let tree = try sync(try local.splitBlock(at: TextPosition(block: [0], offset: 5)))
        #expect(tree[path: [0]] == PMNode(.heading, attrs: ["level": 1], [text("Spike")]))
        #expect(tree[path: [1]] == PMNode(.heading, attrs: ["level": 1], [text(" S-1 fixture")]))
    }

    @Test func typingIntoAnEmptyParagraphAndTableCell() throws {
        var tree = try sync(try local.insertText("now", at: TextPosition(block: [13], offset: 0), marks: [italic]))
        #expect(tree[path: [13]] == paragraph(text("now", italic)))
        tree = try sync(try local.insertText("!", at: TextPosition(block: [10, 1, 0, 0], offset: 5), marks: []))
        #expect(tree[path: [10, 1, 0, 0]]?.textContent == "Alpha!")
    }

    @Test func outOfRangeEditsThrowInsteadOfAborting() throws {
        #expect(throws: YrsError.self) { try local.insertText("x", at: TextPosition(block: [0], offset: 999), marks: []) }
        #expect(throws: YrsError.self) { try local.deleteText(in: [0], from: 10, length: 999) }
        #expect(throws: YrsError.self) { try local.insertText("x", at: TextPosition(block: [99], offset: 0), marks: []) }
        #expect(throws: YrsError.self) { try local.toggleMark(bold, in: [8], from: 0, length: 2) } // codeBlock
        #expect(throws: YrsError.invalidUpdate(code: 3)) { try local.apply(update: Data([1, 2, 3])) }
        #expect(try local.prosemirrorJSON() == Fixture.tree("base.json"))
    }

    @Test func relativePositionsFromJavaScriptResolve() throws {
        let info = try Fixture.json("js-relpos.json")
        let rel = try JSONSerialization.data(withJSONObject: try #require(info["relpos"]))
        let pos = try local.resolveRelativePosition(json: String(decoding: rel, as: UTF8.self))
        #expect(pos == TextPosition(block: [12], offset: try #require(info["expectedIndex"] as? Int)))
    }

    @Test func relativePositionsFollowConcurrentEdits() throws {
        let caret = try local.relativePositionJSON(for: TextPosition(block: [0], offset: 6)) // before "S-1"
        // Someone else types at the start of the heading.
        let other = try YrsDocument(state: local.encodeStateAsUpdate(), clientID: 99)
        try local.apply(update: try #require(try other.insertText(">> ", at: TextPosition(block: [0], offset: 0), marks: [])))
        #expect(try local.resolveRelativePosition(json: caret) == TextPosition(block: [0], offset: 9))
    }
}
