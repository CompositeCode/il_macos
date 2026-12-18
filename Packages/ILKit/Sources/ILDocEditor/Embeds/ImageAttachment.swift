import AppKit
import ILDocModel

/// Loads document images (`image.src`). Shared, cached; a protocol so tests don't hit the network.
@MainActor
public protocol DocumentImageLoader: AnyObject {
    func image(for url: URL) async -> NSImage?
}

@MainActor
public final class URLSessionImageLoader: DocumentImageLoader {
    public static let shared = URLSessionImageLoader()
    private let cache = NSCache<NSURL, NSImage>()
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
        cache.countLimit = 200
    }

    public func image(for url: URL) async -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// Inline `image {src, alt}`: loaded, scaled to fit the line (at most 480 pt tall), with the alt
/// text as its accessibility label and tooltip. The context menu edits the alt text.
@MainActor
final class ImageAttachment: ViewAttachment {
    weak var host: DocumentModelBridge?
    private(set) var loaded: NSImage?
    private weak var imageView: NSImageView?

    var alt: String { node.attrs?["alt"]?.stringValue ?? "" }
    var src: String { node.attrs?["src"]?.stringValue ?? "" }

    override func makeView() -> NSView {
        let view = ImageAttachmentView(attachment: self)
        view.image = loaded ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.toolTip = alt.isEmpty ? nil : alt
        view.setAccessibilityLabel(alt.isEmpty ? "Image without a description" : alt)
        view.setAccessibilityRole(.image)
        imageView = view
        if loaded == nil { load() }
        return view
    }

    override func size(forWidth width: CGFloat) -> CGSize {
        guard let loaded, loaded.size.width > 0, loaded.size.height > 0 else { return CGSize(width: 20, height: 16) }
        let scale = min(1, width / loaded.size.width, 480 / loaded.size.height)
        return CGSize(width: floor(loaded.size.width * scale), height: floor(loaded.size.height * scale))
    }

    func load() {
        guard let url = URL(string: src), url.scheme?.hasPrefix("http") == true else { return }
        let loader = host?.imageLoader ?? URLSessionImageLoader.shared
        Task { [weak self] in
            guard let image = await loader.image(for: url), let self else { return }
            self.loaded = image
            self.imageView?.image = image
            self.host?.invalidateLayout(of: self)
        }
    }
}

@MainActor
final class ImageAttachmentView: NSImageView {
    weak var attachment: ImageAttachment?

    init(attachment: ImageAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let attachment, let host = attachment.host, !host.document.isReadOnly else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Edit Alt Text…", action: #selector(editAlt), keyEquivalent: "").target = self
        return menu
    }

    @objc func editAlt() {
        guard let attachment, let host = attachment.host else { return }
        let alert = NSAlert()
        alert.messageText = "Describe this image"
        alert.informativeText = "Alt text helps people who use screen readers."
        let field = NSTextField(string: attachment.alt)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        host.setAlt(field.stringValue, of: attachment)
    }
}

extension DocumentModelBridge {
    /// Relays out the line holding `attachment` (an image finished loading).
    func invalidateLayout(of attachment: NSTextAttachment) {
        guard let location = characterIndex(of: attachment), let layout = textView.textLayoutManager,
              let range = textRange(NSRange(location: location, length: 1)) else { return }
        layout.invalidateLayout(for: range)
        textView.needsDisplay = true
    }

    func characterIndex(of attachment: NSTextAttachment) -> Int? {
        var found: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as AnyObject?) === attachment { found = range.location; stop.pointee = true }
        }
        return found
    }

    /// Sets an inline image's alt text.
    @discardableResult
    func setAlt(_ alt: String, of attachment: NSTextAttachment) -> Bool {
        guard let location = characterIndex(of: attachment), let pos = position(at: location) else { return false }
        return setImageAlt(alt, at: pos)
    }

    /// Sets the alt text of the image just after `pos`.
    @discardableResult
    public func setImageAlt(_ alt: String, at pos: TextPosition) -> Bool {
        let selection = selectedRange
        let done = run { root in
            guard let block = root[path: pos.block] else { return nil }
            let (head, rest) = Inline.split(block.children, at: pos.offset)
            guard var image = rest.first, image.type == "image" else { return nil }
            var attrs = image.attrs ?? [:]
            attrs["alt"] = alt.isEmpty ? nil : .string(alt)
            image = PMNode(type: "image", attrs: attrs)
            root.update(at: pos.block) { $0.content = head + [image] + rest.dropFirst() }
            return pos
        }
        textView.setSelectedRange(selection)
        return done
    }
}
