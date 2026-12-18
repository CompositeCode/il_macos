import Foundation
import Testing
@testable import ILDocModel

/// Mac ↔ website interop against fixtures produced by the real Yjs + y-prosemirror.
///
/// Set `IL_S1_INTEROP_DIR` (docs/spikes/s1/run-interop.sh does) to also write the Mac's updates
/// for `node interop.mjs verify` to apply in Yjs.
struct InteropTests {

    @Test func webEditsApplyInSwift() throws {
        let doc = try YrsDocument(state: Fixture.data("base.bin"), clientID: ClientID.mac)
        try doc.apply(update: Fixture.data("js-concurrent.bin"))
        #expect(try doc.prosemirrorJSON() == Fixture.tree("js-concurrent.json"))
    }

    @Test func concurrentMacAndWebEditsMergeLikeYjs() throws {
        let doc = try YrsDocument(state: Fixture.data("base.bin"), clientID: ClientID.mac)
        let macUpdates = try applyMacInteropEdits(doc)
        let localTree = try doc.prosemirrorJSON()
        try doc.apply(update: Fixture.data("js-concurrent.bin"))
        let merged = try doc.prosemirrorJSON()

        // The merge in Yjs (written by `verify`) must be identical.
        if let expected = try? Fixture.tree("merged-expected.json") {
            #expect(merged == expected)
        }
        // Spot checks: both concurrent inserts at offset 0 survive; web and Mac edits coexist.
        #expect(merged[path: [2]]?.textContent.hasPrefix("Web: Mac: Plain") == true || merged[path: [2]]?.textContent.hasPrefix("Mac: Web: Plain") == true)
        #expect(merged[path: [1]] == PMNode(.ilEmbed, attrs: ["url": "https://interlinedlist.com/lists/lst_01J", "label": "Reading list"]))
        #expect(merged[path: [7, 0]]?.attrs?["checked"] == true)   // ticked on the web
        #expect(merged[path: [7, 1]]?.attrs?["checked"] == false)  // unticked on the Mac
        #expect(merged[path: [4]]?.attrs?["level"] == 2)
        #expect(merged[path: [8]]?.children.count == 2)            // web's new quote paragraph

        if let dir = ProcessInfo.processInfo.environment["IL_S1_INTEROP_DIR"] {
            let out = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for (i, u) in macUpdates.enumerated() {
                try u.write(to: out.appendingPathComponent(String(format: "swift-update-%02d.bin", i)))
            }
            try localTree.jsonData().write(to: out.appendingPathComponent("swift-local.json"))
            try merged.jsonData().write(to: out.appendingPathComponent("swift-merged.json"))
            try doc.encodeStateAsUpdate().write(to: out.appendingPathComponent("swift-merged-state.bin"))
            // A cursor for Yjs to resolve, in a doc holding only the Mac's edits.
            let macOnly = try YrsDocument(state: Fixture.data("base.bin"), clientID: 50)
            for u in macUpdates { try macOnly.apply(update: u) }
            let rel = try macOnly.relativePositionJSON(for: TextPosition(block: [0], offset: 5))
            let info: [String: Any] = ["relpos": try JSONSerialization.jsonObject(with: Data(rel.utf8)), "index": 5, "textPrefix": "Spike S-1"]
            try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
                .write(to: out.appendingPathComponent("swift-relpos.json"))
        }
    }
}
