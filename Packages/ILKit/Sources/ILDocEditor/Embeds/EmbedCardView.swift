import AppKit
import ILDocModel

/// `ilEmbed {url, label}`: a live card loaded through the host's `EmbedProvider` (the app's link
/// router loaders). Click opens the item; the context menu opens, moves or removes the embed;
/// dragging the card moves its block.
@MainActor
final class EmbedAttachment: ViewAttachment {
    weak var host: DocumentModelBridge?

    var url: String { node.attrs?["url"]?.stringValue ?? "" }
    var label: String { node.attrs?["label"]?.stringValue ?? url }

    override func makeView() -> NSView {
        EmbedCardView(attachment: self)
    }

    override func size(forWidth width: CGFloat) -> CGSize { CGSize(width: min(width, 560), height: 58) }
}

@MainActor
final class EmbedCardView: NSView {
    private weak var attachment: EmbedAttachment?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private(set) var card: EmbedCard?
    private var mouseDownPoint: NSPoint?

    init(attachment: EmbedAttachment) {
        self.attachment = attachment
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 58))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        title.font = .boldSystemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        let kind = EmbedKind.of(attachment.url)
        icon.image = NSImage(systemSymbolName: kind?.symbol ?? "link", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSStackView(views: [icon, text])
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        show(nil, loading: attachment.host?.embeds != nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateLayer() {
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }

    private func load() {
        guard let attachment, let provider = attachment.host?.embeds else { return }
        let url = attachment.url
        Task { [weak self] in
            let card = await provider.card(for: url)
            self?.show(card, loading: false)
        }
    }

    func show(_ card: EmbedCard?, loading: Bool) {
        self.card = card
        guard let attachment else { return }
        if let card {
            title.stringValue = card.title
            detail.stringValue = card.subtitle
        } else {
            title.stringValue = attachment.label
            detail.stringValue = loading ? "Loading…" : attachment.url
        }
        let kind = card.map { "\($0.kind.rawValue.capitalized): " } ?? ""
        setAccessibilityLabel("Embedded \(kind)\(title.stringValue)")
        setAccessibilityHelp("Opens it. The context menu moves or removes the embed.")
        toolTip = attachment.url
    }

    // MARK: Interaction

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4,
              let attachment, let bridge = attachment.host, let index = bridge.topBlockIndex(of: attachment) else { return }
        mouseDownPoint = nil
        bridge.textView.beginBlockDrag(topIndex: index, event: event, image: snapshot())
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard mouseDownPoint != nil, event.clickCount == 1 else { return }
        open()
    }

    override func accessibilityPerformPress() -> Bool { open(); return true }

    @objc func open() {
        guard let attachment else { return }
        attachment.host?.embeds?.open(url: attachment.url)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(open), keyEquivalent: "").target = self
        guard let bridge = attachment?.host, !bridge.document.isReadOnly else { return menu }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Move Up", action: #selector(moveEmbedUp), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Move Down", action: #selector(moveEmbedDown), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Remove Embed", action: #selector(remove), keyEquivalent: "").target = self
        return menu
    }

    @objc func moveEmbedUp() { move(by: -1) }
    @objc func moveEmbedDown() { move(by: 2) }

    private func move(by delta: Int) {
        guard let attachment, let bridge = attachment.host, let index = bridge.topBlockIndex(of: attachment) else { return }
        bridge.moveTopBlock(from: index, to: index + delta)
    }

    @objc func remove() {
        guard let attachment, let bridge = attachment.host, let index = bridge.topBlockIndex(of: attachment) else { return }
        bridge.removeTopBlock(index)
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }
}

extension DocumentModelBridge {
    /// The top-level block holding an attachment (embeds, rules, tables), found by identity.
    func topBlockIndex(of attachment: NSTextAttachment) -> Int? {
        var found: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as AnyObject?) === attachment { found = range.location; stop.pointee = true }
        }
        guard let location = found else { return nil }
        return lineRef(at: location)?.block
    }
}
