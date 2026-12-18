import AppKit
import Foundation
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Lays the editor out in a real (offscreen) window. With `IL_D22_SNAPSHOT_DIR` set, writes a PNG
/// for a visual check (docs/spikes/D-22-gate.md).
@MainActor
struct RenderingTests {
    static let sample = doc(
        h(1, "Release plan"),
        p(text("Mixed "), text("bold", bold), text(" and "), text("italic", italic), text(" and "),
          text("code", PMMark(.code)), text(" and a "), text("link", PMMark(.link, attrs: ["href": "https://interlinedlist.com"])), text(".")),
        ul(li(p("First bullet"), ul(li(p("Nested bullet")))), li(p("Second bullet"))),
        PMNode(.orderedList, attrs: ["start": 3, "type": "a"], [li(p("Lettered c")), li(p("Lettered d"))]),
        tasks(task(false, p("Open task")), task(true, p("Done task"))),
        quote(p("A quoted paragraph that is long enough to wrap onto a second line in the window.")),
        PMNode(.codeBlock, attrs: ["language": "swift"], [.text("let x = 1\nprint(x)")]),
        PMNode(.horizontalRule),
        embed("https://interlinedlist.com/lists/l_01J", "Reading list"),
        table(row(cell("Item", header: true), cell("Qty", header: true), cell("Notes", header: true)),
              row(cell("Apples"), cell("3"), cell("Green, from the market")),
              row(cell("Pears"), cell("12"), cell(""))),
        p("After the table.")
    )

    @Test func layoutInAWindowShowsAttachmentsAndMarkers() async throws {
        let e = try Harness(Self.sample)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 1000), styleMask: [.titled], backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.documentView = e.view
        e.view.frame = NSRect(x: 0, y: 0, width: 720, height: 1000)
        window.contentView = scroll
        let layout = try #require(e.view.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        e.view.layoutSubtreeIfNeeded()
        e.view.display()
        // Attachment views measure themselves once they exist (deferred to the next turn).
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        layout.ensureLayout(for: layout.documentRange)
        e.view.layoutSubtreeIfNeeded()
        e.view.display()

        var markers: [LineDecoration.Marker] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let block = fragment as? BlockLayoutFragment, let decoration = block.decoration { markers.append(decoration.marker) }
            return true
        }
        #expect(markers.contains(.bullet(level: 0)))
        #expect(markers.contains(.bullet(level: 1)))
        #expect(markers.contains(.ordered("c.")))
        #expect(markers.contains(.task(checked: true)))
        let table = try #require(e.bridge.attachments.table(atTop: 9))
        let height = table.size(forWidth: 600).height
        #expect(height > 60 && height < 140, "three single-line rows, got \(height)")

        // A collaborator's cursor in the quote.
        let anchor = try e.document.yrs.anchorJSON(for: TextPosition(block: [5, 0], offset: 2))
        let head = try e.document.yrs.anchorJSON(for: TextPosition(block: [5, 0], offset: 8))
        let peer = DocumentAwareness.Peer(id: 7, name: "Grace", color: "#d6409f", anchorJSON: anchor, headJSON: head,
                                          clock: 1, lastSeen: ContinuousClock().now)
        #expect(e.bridge.showRemoteCursors([peer]).count == 1)
        #expect(e.bridge.remoteCursorOverlay.marks.count == 1)

        if let dir = ProcessInfo.processInfo.environment["IL_D22_SNAPSHOT_DIR"] {
            e.view.display()
            let bounds = e.view.bounds
            let rep = try #require(e.view.bitmapImageRepForCachingDisplay(in: bounds))
            e.view.cacheDisplay(in: bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("d22-editor.png"))
        }
    }
}
