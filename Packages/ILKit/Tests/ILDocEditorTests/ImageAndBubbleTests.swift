import AppKit
import Testing
@testable import ILDocEditor
@testable import ILDocModel

@MainActor
final class FakeImageLoader: DocumentImageLoader {
    var requested: [URL] = []
    let image: NSImage = {
        let image = NSImage(size: NSSize(width: 800, height: 400))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 800, height: 400).fill()
        image.unlockFocus()
        return image
    }()
    func image(for url: URL) async -> NSImage? { requested.append(url); return image }
}

/// Images (loading, size, alt text, paste) and the Send to… bubble.
@MainActor
struct ImageAndBubbleTests {
    let picture = PMNode(type: "image", attrs: ["src": "https://cdn.interlinedlist.com/a.png", "alt": "Old"])

    @Test func imagesLoadScaleToTheLineAndEditTheirAltText() async throws {
        let e = try Harness(doc(p(text("a"), picture, text("b"))))
        let loader = FakeImageLoader()
        e.bridge.imageLoader = loader
        try e.bridge.reload()
        let attachment = try #require(e.bridge.storage.attribute(.attachment, at: 1, effectiveRange: nil) as? ImageAttachment)
        let view = attachment.makeView()
        #expect(view.accessibilityLabel() == "Old")
        for _ in 0..<20 where attachment.loaded == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(loader.requested == [URL(string: "https://cdn.interlinedlist.com/a.png")!])
        #expect(attachment.size(forWidth: 400) == CGSize(width: 400, height: 200), "scaled to the line's width")
        #expect(attachment.size(forWidth: 2000) == CGSize(width: 800, height: 400), "never enlarged")

        #expect(e.bridge.setAlt("A blue chart", of: attachment))
        #expect(e.tree == doc(p(text("a"), PMNode(type: "image", attrs: ["src": "https://cdn.interlinedlist.com/a.png", "alt": "A blue chart"]), text("b"))))
        e.checkConsistent()
    }

    @Test func pastedImageDataGoesToTheHostForUpload() throws {
        let e = try Harness(doc(p("")))
        var received: [(Int, String, String)] = []
        e.bridge.onImagePaste = { data, name, type in received.append((data.count, name, type)) }
        let board = pasteboard()
        board.clearContents()
        let tiff = try #require(FakeImageLoader().image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        board.setData(png, forType: .png)
        e.bridge.paste(from: board)
        #expect(received.count == 1 && received.first?.1 == "Pasted image.png" && received.first?.2 == "image/png")
        #expect(e.tree == doc(p("")), "nothing is inserted until the upload finishes")

        // Image data next to text (a copy from a web page) pastes the text.
        board.clearContents()
        board.setData(png, forType: .png)
        board.setString("caption", forType: .string)
        e.bridge.paste(from: board)
        #expect(received.count == 1)
        #expect(e.tree == doc(p("caption")))
    }

    @Test func theSendToBubbleFollowsTheSelection() throws {
        let e = try Harness(doc(p("Send this part")))
        #expect(!e.bridge.wantsSelectionBubble, "no host handler: no bubble")
        var sent = 0
        e.bridge.onSendSelection = { sent += 1 }
        #expect(!e.bridge.wantsSelectionBubble, "no selection: no bubble")
        e.select(from: ([0], 5), to: ([0], 9))
        #expect(e.bridge.wantsSelectionBubble)
        e.bridge.selectionBubble.performClick(nil)
        #expect(sent == 1)
        #expect(e.bridge.selectedMarkdown == "this")
    }
}
