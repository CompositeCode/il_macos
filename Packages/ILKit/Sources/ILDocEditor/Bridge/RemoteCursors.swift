import AppKit
import ILDocModel

/// A collaborator's caret and selection, resolved to buffer offsets.
public struct RemoteCursor: Equatable, Sendable {
    public var id: UInt64
    public var name: String
    public var color: String
    public var anchor: Int
    public var head: Int
}

/// Draws collaborators' carets with name flags over the text view. Selections are shown with
/// TextKit 2 rendering attributes, which never touch the text storage (so never the model).
@MainActor
final class RemoteCursorOverlay: NSView {
    struct Mark { var caret: CGRect; var name: String; var color: NSColor }
    var marks: [Mark] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        for mark in marks {
            mark.color.setFill()
            NSRect(x: mark.caret.minX - 1, y: mark.caret.minY, width: 2, height: max(mark.caret.height, 14)).fill()
            let label = NSAttributedString(string: mark.name, attributes: [.font: font, .foregroundColor: NSColor.white])
            let size = label.size()
            let flag = NSRect(x: mark.caret.minX - 1, y: mark.caret.minY - size.height - 2, width: size.width + 6, height: size.height + 2)
            NSBezierPath(roundedRect: flag, xRadius: 3, yRadius: 3).fill()
            label.draw(at: NSPoint(x: flag.minX + 3, y: flag.minY + 1))
        }
    }
}

extension NSColor {
    /// `#rrggbb` as used in awareness `user.color`.
    convenience init(hexString: String) {
        let hex = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt32(hex, radix: 16) ?? 0x888888
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

extension DocumentModelBridge {
    /// Resolves collaborators' relative positions and draws their carets and selections.
    /// Returns what was drawn (peers whose positions don't resolve, e.g. in a deleted block, are skipped).
    @discardableResult
    public func showRemoteCursors(_ peers: [DocumentAwareness.Peer]) -> [RemoteCursor] {
        guard let scope else { return [] }
        func resolved(_ json: String?) -> Int? {
            guard let json, let pos = try? document.yrs.resolveAnchor(json: json), pos.block.starts(with: scope) else { return nil }
            return offset(for: TextPosition(block: Array(pos.block.dropFirst(scope.count)), offset: pos.offset))
        }
        let cursors = peers.compactMap { peer -> RemoteCursor? in
            guard let head = resolved(peer.headJSON) else { return nil }
            return RemoteCursor(id: peer.id, name: peer.name, color: peer.color, anchor: resolved(peer.anchorJSON) ?? head, head: head)
        }.sorted { $0.id < $1.id }
        drawRemoteCursors(cursors)
        return cursors
    }

    private func textRange(_ range: NSRange) -> NSTextRange? {
        guard let content = textView.textContentStorage,
              let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    private func drawRemoteCursors(_ cursors: [RemoteCursor]) {
        guard let layout = textView.textLayoutManager else { return }
        layout.removeRenderingAttribute(.backgroundColor, for: layout.documentRange)
        let overlay = remoteCursorOverlay
        var marks: [RemoteCursorOverlay.Mark] = []
        for cursor in cursors {
            let color = NSColor(hexString: cursor.color)
            let lo = min(cursor.anchor, cursor.head), hi = max(cursor.anchor, cursor.head)
            if hi > lo, let range = textRange(NSRange(location: lo, length: hi - lo)) {
                layout.addRenderingAttribute(.backgroundColor, value: color.withAlphaComponent(0.25), for: range)
            }
            guard let caretRange = textRange(NSRange(location: cursor.head, length: 0)) else { continue }
            layout.ensureLayout(for: caretRange)
            var caret: CGRect?
            layout.enumerateTextSegments(in: caretRange, type: .standard, options: []) { _, frame, _, _ in
                caret = frame
                return false
            }
            if let caret {
                let origin = textView.textContainerOrigin
                marks.append(.init(caret: caret.offsetBy(dx: origin.x, dy: origin.y), name: cursor.name, color: color))
            }
        }
        overlay.frame = textView.bounds
        overlay.marks = marks
    }

    var remoteCursorOverlay: RemoteCursorOverlay {
        if let existing = textView.subviews.compactMap({ $0 as? RemoteCursorOverlay }).first { return existing }
        let overlay = RemoteCursorOverlay(frame: textView.bounds)
        overlay.autoresizingMask = [.width, .height]
        textView.addSubview(overlay)
        return overlay
    }
}
