import Foundation
import Testing
@testable import ILDocModel

/// Rough timings for a document at the 2 MB limit (spec 7.3 size guard). The S-1 report
/// quotes release-build numbers (`swift test -c release --filter PerformanceTests`).
struct PerformanceTests {
    static func largeDocument(bytes: Int) -> PMNode {
        let sentence = "The quick brown fox jumps over the lazy dog, then reads the InterlinedList docs. "
        var blocks: [PMNode] = []
        var size = 0
        var i = 0
        while size < bytes {
            let body = String(repeating: sentence, count: 2)
            switch i % 10 {
            case 0: blocks.append(PMNode(.heading, attrs: ["level": 2], [text("Section \(i)")]))
            case 5: blocks.append(PMNode(.bulletList, [PMNode(.listItem, [paragraph(text(body))])]))
            default: blocks.append(paragraph(text("Para \(i) "), text(body, bold), text("tail")))
            }
            size += body.utf8.count + 16
            i += 1
        }
        return PMNode(.doc, blocks)
    }

    @Test func twoMegabyteDocument() throws {
        let clock = ContinuousClock()
        let tree = Self.largeDocument(bytes: 2_000_000)
        let author = YrsDocument(clientID: 1)
        var update: Data?
        let build = try clock.measure { update = try author.replaceContent(with: tree) }
        let state = try #require(update)
        var doc: YrsDocument?
        let load = try clock.measure { doc = try YrsDocument(state: state, clientID: 2) }
        let loaded = try #require(doc)
        var read = PMNode(type: "doc")
        let toTree = try clock.measure { read = try loaded.prosemirrorJSON() }
        var buffer = NSAttributedString()
        let render = clock.measure { buffer = BlockRenderer.render(read).0 }
        let last = [try #require(tree.children.lastIndex { $0.type == "paragraph" })]
        var editUpdate: Data?
        let edit = try clock.measure {
            editUpdate = try loaded.insertText("x", at: TextPosition(block: last, offset: 0), marks: [])
        }
        let encode = try clock.measure { _ = try loaded.encodeStateAsUpdate() }
        #expect(read == tree)
        #expect(editUpdate != nil)
        print("""
        S-1 perf (\(tree.children.count) blocks, buffer \(buffer.length) UTF-16, state \(state.count) B):
          build \(build), load \(load), tree \(toTree), render \(render),
          one keystroke at the end \(edit) (update \(editUpdate?.count ?? 0) B), encode state \(encode)
        """)
    }
}
