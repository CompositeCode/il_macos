import Foundation
import Testing
@testable import ILDocModel

/// Concurrent edits merge to the same document on every replica, whatever the order.
struct ConcurrencyTests {

    @Test func twoMacsConvergeInBothOrders() throws {
        let base = try Fixture.data("base.bin")
        let a = try YrsDocument(state: base, clientID: 10)
        let b = try YrsDocument(state: base, clientID: 11)
        let c = try YrsDocument(state: base, clientID: 12) // applies everything in a third order

        var fromA: [Data] = [], fromB: [Data] = []
        // Same position, same paragraph, overlapping formatting, structural edits.
        fromA += [try #require(try a.insertText("A1 ", at: TextPosition(block: [0], offset: 0), marks: []))]
        fromB += [try #require(try b.insertText("B1 ", at: TextPosition(block: [0], offset: 0), marks: [bold]))]
        fromA += [try #require(try a.toggleMark(italic, in: [1], from: 0, length: 20))]
        fromB += [try #require(try b.deleteText(in: [1], from: 3, length: 10))]
        fromA += [try #require(try a.toggleTaskItem(at: [6, 0]))]
        fromB += [try #require(try b.toggleTaskItem(at: [6, 0]))]
        fromA += [try #require(try a.insertEmbed(url: "https://interlinedlist.com/m/1", label: "one", at: [5]))]
        fromB += [try #require(try b.insertEmbed(url: "https://interlinedlist.com/m/2", label: "two", at: [5]))]
        fromA += [try #require(try a.setHeading(level: 6, at: [3]))]
        fromB += [try #require(try b.insertText("!", at: TextPosition(block: [3], offset: 5), marks: []))]
        fromA += [try #require(try a.deleteBlock(at: [11]))] // the table (after the embed at 5)
        fromB += [try #require(try b.insertText(" cell", at: TextPosition(block: [11, 1, 1, 0], offset: 1), marks: []))]

        for u in fromB { try a.apply(update: u) }
        for u in fromA { try b.apply(update: u) }
        for u in (fromA + fromB).reversed() { try c.apply(update: u) }

        let tree = try a.prosemirrorJSON()
        #expect(try b.prosemirrorJSON() == tree)
        #expect(try c.prosemirrorJSON() == tree)
        #expect(try a.stateVector() == b.stateVector())
        // Both inserts at offset 0 survive (order decided by client ID, the same everywhere).
        #expect(tree[path: [0]]?.textContent.hasPrefix("A1 B1 ") == true)
        // Both embeds are there; the table delete wins over the concurrent cell edit.
        #expect(tree.children.filter { $0.type == "ilEmbed" }.count == 3)
        #expect(!tree.children.contains { $0.type == "table" })
    }

    @Test func blockTypeChangeDropsAConcurrentEditInsideIt() throws {
        // A Yjs element can't be renamed, so paragraph → heading replaces the element. A
        // concurrent edit inside the old paragraph is lost: the same on every client, and the
        // same as the website (y-prosemirror replaces the node too). Documented in S-1.
        let base = try Fixture.data("base.bin")
        let a = try YrsDocument(state: base, clientID: 10)
        let b = try YrsDocument(state: base, clientID: 11)
        let ua = try #require(try a.setHeading(level: 2, at: [12])) // Emoji paragraph
        let ub = try #require(try b.insertText("LOST ", at: TextPosition(block: [12], offset: 0), marks: []))
        try a.apply(update: ub); try b.apply(update: ua)
        #expect(try a.prosemirrorJSON() == b.prosemirrorJSON())
        #expect(try a.prosemirrorJSON()[path: [12]]?.textContent.contains("LOST") == false)
    }

    @Test func applyingTheSameUpdateTwiceIsHarmless() throws {
        let a = try YrsDocument(state: Fixture.data("base.bin"), clientID: 10)
        let b = try YrsDocument(state: Fixture.data("base.bin"), clientID: 11)
        let u = try #require(try a.insertText("x", at: TextPosition(block: [0], offset: 0), marks: []))
        try b.apply(update: u); try b.apply(update: u)
        try b.apply(update: try Fixture.data("base.bin"))
        #expect(try b.prosemirrorJSON() == a.prosemirrorJSON())
    }

    @Test func catchUpWithStateVectorDiff() throws {
        // Reconnect path: send what the server lacks (encodeStateAsUpdate(doc, serverSV)).
        let server = try YrsDocument(state: Fixture.data("base.bin"), clientID: 20)
        let mac = try YrsDocument(state: Fixture.data("base.bin"), clientID: 21)
        _ = try mac.insertText("offline ", at: TextPosition(block: [0], offset: 0), marks: [])
        _ = try mac.toggleTaskItem(at: [6, 1])
        let missing = try mac.encodeStateAsUpdate(since: server.stateVector())
        try server.apply(update: missing)
        #expect(try server.prosemirrorJSON() == mac.prosemirrorJSON())
    }
}
