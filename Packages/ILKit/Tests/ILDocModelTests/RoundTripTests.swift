import Foundation
import Testing
@testable import ILDocModel

struct SchemaTests {
    /// The vendored contract must be the schema this build implements (spec 7.3 step 5).
    @Test func schemaVersionAndNamesMatchTheVendoredContract() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/doc-schema.json")
        let contract = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(contract["schema_version"] as? String == DocSchema.version)
        let nodes = Set((contract["nodes"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        let marks = Set((contract["marks"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        #expect(nodes == Set(DocSchema.Node.allCases.map(\.rawValue)))
        #expect(marks == Set(DocSchema.Mark.allCases.map(\.rawValue)))
    }
}

struct RoundTripTests {
    /// A document written by the real Yjs/y-prosemirror loads into yrs as the same tree.
    @Test func loadsTheWebsiteFixtureExactly() throws {
        let doc = try YrsDocument(state: Fixture.data("base.bin"), clientID: ClientID.mac)
        #expect(try doc.prosemirrorJSON() == Fixture.tree("base.json"))
    }

    @Test func fixtureCoversEveryNodeAndMark() throws {
        let tree = try Fixture.tree("base.json")
        var nodes = Set<String>(), marks = Set<String>()
        func walk(_ n: PMNode) {
            nodes.insert(n.type)
            n.marks?.forEach { marks.insert($0.type) }
            n.children.forEach(walk)
        }
        walk(tree)
        #expect(nodes == Set(DocSchema.Node.allCases.map(\.rawValue)))
        #expect(marks == Set(DocSchema.Mark.allCases.map(\.rawValue)))
    }

    /// Swift writes the whole fixture tree itself; it reads back, and survives encode → decode.
    @Test func writesTheWholeFixtureFromSwift() throws {
        let expected = try Fixture.tree("base.json")
        let doc = YrsDocument(clientID: ClientID.mac)
        let update = try #require(try doc.replaceContent(with: expected))
        #expect(try doc.prosemirrorJSON() == expected)
        let copy = try YrsDocument(state: update, clientID: ClientID.otherMac)
        #expect(try copy.prosemirrorJSON() == expected)
    }

    static let samples: [(String, PMNode)] = [
        ("paragraph", paragraph(text("plain"))),
        ("heading", PMNode(.heading, attrs: ["level": 4], [text("Heading")])),
        ("blockquote", PMNode(.blockquote, [paragraph(text("quote"))])),
        ("bulletList", PMNode(.bulletList, [PMNode(.listItem, [paragraph(text("a"))])])),
        ("orderedList", PMNode(.orderedList, attrs: ["start": 7, "type": "i"], [PMNode(.listItem, [paragraph(text("vii"))])])),
        ("taskList", PMNode(.taskList, [PMNode(.taskItem, attrs: ["checked": true], [paragraph(text("done"))])])),
        ("codeBlock", PMNode(.codeBlock, attrs: ["language": "js"], [text("a()\nb()")])),
        ("horizontalRule", PMNode(.horizontalRule)),
        ("hardBreak", paragraph(text("a"), PMNode(.hardBreak), text("b"))),
        ("image", paragraph(PMNode(.image, attrs: ["src": "https://x/y.png", "alt": "y", "width": 10, "height": 20]))),
        ("table", PMNode(.table, [
            PMNode(.tableRow, [PMNode(.tableHeader, attrs: ["colspan": 1, "rowspan": 1, "align": "center"], [paragraph(text("H"))])]),
            PMNode(.tableRow, [PMNode(.tableCell, attrs: ["colspan": 2, "rowspan": 1, "colwidth": [100, 50]], [paragraph(text("C"))])]),
        ])),
        ("ilEmbed", PMNode(.ilEmbed, attrs: ["url": "https://interlinedlist.com/d/doc_1", "label": "Doc"])),
        ("bold", paragraph(text("b", PMMark(.bold)))),
        ("italic", paragraph(text("i", PMMark(.italic)))),
        ("strike", paragraph(text("s", PMMark(.strike)))),
        ("underline", paragraph(text("u", PMMark(.underline)))),
        ("code", paragraph(text("c", PMMark(.code)))),
        ("link", paragraph(text("l", PMMark(.link, attrs: ["href": "https://a.b", "target": "_blank", "rel": "noopener noreferrer nofollow", "class": nil, "title": nil])))),
        ("stacked marks", paragraph(text("x", PMMark(.bold), PMMark(.italic), PMMark(.strike), PMMark(.underline)), text("y"), text("z", PMMark(.bold)))),
    ]

    /// Every node and mark: Y round trip and attributed-buffer round trip.
    @Test(arguments: samples.map(\.0))
    func roundTrips(_ name: String) throws {
        let block = try #require(Self.samples.first { $0.0 == name }?.1)
        let tree = PMNode(.doc, [block]).normalized()

        let doc = YrsDocument(clientID: ClientID.mac)
        let update = try #require(try doc.replaceContent(with: tree))
        #expect(try YrsDocument(state: update).prosemirrorJSON() == tree)

        let (buffer, _) = BlockRenderer.render(tree)
        #expect(BlockRenderer.parse(buffer) == tree)
    }

    @Test func attributedBufferRoundTripsTheWholeFixture() throws {
        let tree = try Fixture.tree("base.json")
        let (buffer, layout) = BlockRenderer.render(tree)
        #expect(BlockRenderer.parse(buffer) == tree)
        // One line per textblock or block leaf.
        #expect(layout.lines.count == buffer.string.filter { $0 == "\n" }.count)
        // Buffer offset <-> model position: the image in paragraph 2.
        let imageOffset = (buffer.string as NSString).range(of: BlockRenderer.objectReplacement).location
        let pos = try #require(layout.position(forBufferOffset: imageOffset))
        #expect(pos == TextPosition(block: [2], offset: "Line one".utf16.count + 1 + "line two with an image ".utf16.count))
        #expect(layout.bufferOffset(for: pos) == imageOffset)
    }

    @Test func markdownPreview() throws {
        let md = MarkdownSerializer.markdown(try Fixture.tree("base.json"))
        #expect(md.hasPrefix("# Spike S-1 fixture\n\n"))
        #expect(md.contains("**bold**"))
        #expect(md.contains("<u>underline</u>"))
        #expect(md.contains("[link](https://interlinedlist.com \"IL\")"))
        #expect(md.contains("**_both_**"))
        #expect(md.contains("Line one\\\nline two"))
        #expect(md.contains("![Alt text](https://cdn.interlinedlist.com/a.png \"A title\")"))
        #expect(md.contains("3. Third\n4. Fourth"))
        #expect(md.contains("- [ ] Open task\n- [x] Done task\n  - [ ] Nested task"))
        #expect(md.contains("- Second bullet\n  - Nested bullet"))
        #expect(md.contains("```swift\nlet x = 1\nprint(x)\n```"))
        #expect(md.contains("| Name | Value |\n| :--- | --- |\n| Alpha | **1** |"))
        #expect(md.contains("[A message](https://interlinedlist.com/m/msg_01J \"il-embed\")"))
        #expect(md.contains("> Quoted _text_"))
    }
}
