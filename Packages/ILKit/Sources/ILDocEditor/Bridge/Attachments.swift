import AppKit
import ILDocModel

/// An attachment that TextKit 2 shows as a live view (`NSTextAttachmentViewProvider`).
@MainActor
class ViewAttachment: NSTextAttachment {
    let node: PMNode

    init(node: PMNode) {
        self.node = node
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
        // Without an image TextKit draws the generic document icon under (and over) the view.
        image = Self.transparent
    }

    private static let transparent: NSImage = {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        image.lockFocus()
        NSColor.clear.set()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        image.unlockFocus()
        return image
    }()

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The view to show (created once per provider).
    func makeView() -> NSView { NSView() }
    /// Size for a line fragment of `width`.
    func size(forWidth width: CGFloat) -> CGSize { CGSize(width: width, height: 24) }

    override nonisolated func viewProvider(for parentView: NSView?, location: any NSTextLocation,
                                           textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = ViewAttachmentProvider(textAttachment: self, parentView: parentView,
                                              textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }
}

final class ViewAttachmentProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        // TextKit calls this on the main thread.
        nonisolated(unsafe) let attachment = textAttachment as? ViewAttachment
        let made = MainActor.assumeIsolated { attachment?.makeView() }
        view = made
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        let width = max(proposedLineFragment.width - position.x - 8, 80)
        nonisolated(unsafe) let attachment = textAttachment as? ViewAttachment
        let size = MainActor.assumeIsolated { attachment?.size(forWidth: width) } ?? CGSize(width: width, height: 24)
        return CGRect(origin: .zero, size: size)
    }
}

/// `ilEmbed {url, label}`: a card (the app's link router loads live content in Phase 3).
final class EmbedAttachment: ViewAttachment {
    override func makeView() -> NSView {
        let url = node.attrs?["url"]?.stringValue ?? ""
        let label = node.attrs?["label"]?.stringValue ?? url
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        let title = NSTextField(labelWithString: label)
        title.font = .boldSystemFont(ofSize: 13)
        let detail = NSTextField(labelWithString: url)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        let icon = NSImageView(image: NSImage(systemSymbolName: Self.symbol(for: url), accessibilityDescription: nil) ?? NSImage())
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSStackView(views: [icon, text])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        box.contentView = row
        box.setAccessibilityLabel("Embedded \(label)")
        return box
    }

    override func size(forWidth width: CGFloat) -> CGSize { CGSize(width: min(width, 520), height: 54) }

    static func symbol(for url: String) -> String {
        if url.contains("/lists/") { return "list.bullet.rectangle" }
        if url.contains("/docs/") || url.contains("/d_") { return "doc.text" }
        return "text.bubble"
    }
}

final class RuleAttachment: ViewAttachment {
    override func makeView() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
    override func size(forWidth width: CGFloat) -> CGSize { CGSize(width: width, height: 12) }
}

/// Inline `image {src, alt}`: a placeholder with the alt text (loading happens in Phase 3).
final class ImageAttachment: ViewAttachment {
    override func makeView() -> NSView {
        let alt = node.attrs?["alt"]?.stringValue ?? ""
        let view = NSImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: alt) ?? NSImage())
        view.toolTip = alt
        view.setAccessibilityLabel(alt.isEmpty ? "Image" : alt)
        return view
    }
    override func size(forWidth width: CGFloat) -> CGSize { CGSize(width: 20, height: 16) }
}

/// Owns the attachments of one bridge, and knows which table attachment sits on which line.
@MainActor
final class AttachmentStore: AttachmentFactory {
    weak var bridge: DocumentModelBridge?
    private var tables: [Int: TableAttachment] = [:]

    func attachment(for node: PMNode, path: [Int]) -> NSTextAttachment {
        switch node.type {
        case "ilEmbed": return EmbedAttachment(node: node)
        case "horizontalRule": return RuleAttachment(node: node)
        case "image": return ImageAttachment(node: node)
        case "table":
            let table = TableAttachment(node: node)
            table.host = bridge
            table.path = path
            return table
        default: return NSTextAttachment()
        }
    }

    func table(atTop index: Int) -> TableAttachment? { tables[index] }

    /// After a re-render: each table attachment learns its current path.
    func reindex(blocks: [RenderedBlock], root: PMNode) {
        guard let bridge else { return }
        tables = [:]
        for (b, block) in blocks.enumerated() {
            for line in block.lines where line.kind == .table {
                let location = block.location + line.offset
                guard location < bridge.storage.length,
                      let attachment = bridge.storage.attribute(.attachment, at: location, effectiveRange: nil) as? TableAttachment else { continue }
                attachment.path = [b] + line.path
                if line.path.isEmpty { tables[b] = attachment }
            }
        }
    }

    var allTables: [TableAttachment] { tables.keys.sorted().compactMap { tables[$0] } }
}
