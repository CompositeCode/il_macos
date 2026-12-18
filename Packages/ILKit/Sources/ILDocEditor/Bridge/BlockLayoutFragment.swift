import AppKit

/// Draws a line's margin: list bullets and numbers, task checkboxes, quote bars and the code
/// block background. Markers aren't characters in the buffer, so buffer offsets stay equal to
/// ProseMirror offsets.
final class BlockLayoutFragment: NSTextLayoutFragment {
    var decoration: LineDecoration?

    static func markerRect(for decoration: LineDecoration, in frame: CGRect) -> CGRect {
        CGRect(x: decoration.contentIndent - 20, y: frame.minY + 3, width: 14, height: 14)
    }

    override var renderingSurfaceBounds: CGRect {
        // Room for the code background to the right edge and markers in the margin.
        super.renderingSurfaceBounds.union(CGRect(x: -layoutFragmentFrame.minX, y: 0,
                                                  width: layoutFragmentFrame.maxX + 2000, height: layoutFragmentFrame.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let decoration {
            let frame = CGRect(origin: CGPoint(x: point.x - layoutFragmentFrame.minX, y: point.y), size: layoutFragmentFrame.size)
            drawBackground(decoration, frame: frame, origin: point, context: context)
        }
        super.draw(at: point, in: context)
        if let decoration { drawMarker(decoration, origin: point, context: context) }
    }

    private func drawBackground(_ decoration: LineDecoration, frame: CGRect, origin: CGPoint, context: CGContext) {
        let left = point(xInContainer: 0, origin: origin)
        if decoration.isCode {
            let width = (textLayoutManager?.textContainer?.size.width ?? 600) - decoration.contentIndent
            let rect = CGRect(x: left + decoration.contentIndent, y: origin.y, width: max(width, 40), height: layoutFragmentFrame.height)
            context.setFillColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.12).cgColor)
            context.fill(rect)
        }
        for x in decoration.quoteBars {
            context.setFillColor(NSColor.tertiaryLabelColor.cgColor)
            context.fill(CGRect(x: left + x, y: origin.y, width: 3, height: layoutFragmentFrame.height))
        }
    }

    private func point(xInContainer x: CGFloat, origin: CGPoint) -> CGFloat {
        origin.x - layoutFragmentFrame.minX + x
    }

    private func drawMarker(_ decoration: LineDecoration, origin: CGPoint, context: CGContext) {
        let box = Self.markerRect(for: decoration, in: layoutFragmentFrame)
        let rect = CGRect(x: point(xInContainer: box.minX, origin: origin), y: origin.y + 3, width: box.width, height: box.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
        switch decoration.marker {
        case .none:
            break
        case .bullet(let level):
            let glyph = ["•", "◦", "▪"][level % 3]
            NSAttributedString(string: glyph, attributes: attrs).draw(at: CGPoint(x: rect.minX + 3, y: rect.minY - 2))
        case .ordered(let label):
            let text = NSAttributedString(string: label, attributes: attrs)
            text.draw(at: CGPoint(x: rect.maxX - text.size().width, y: rect.minY - 2))
        case .task(let checked):
            let name = checked ? "checkmark.square.fill" : "square"
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: checked ? "Done" : "Not done") {
                let tinted = image.withSymbolConfiguration(.init(paletteColors: [checked ? .controlAccentColor : .secondaryLabelColor]))
                (tinted ?? image).draw(in: rect)
            }
        }
    }
}

extension DocumentModelBridge: NSTextLayoutManagerDelegate {
    nonisolated public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                                  in textElement: NSTextElement) -> NSTextLayoutFragment {
        let fragment = BlockLayoutFragment(textElement: textElement, range: textElement.elementRange)
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           let decoration = paragraph.attributedString.attribute(.ilDecoration, at: 0, effectiveRange: nil) as? LineDecoration,
           !decoration.isPlain {
            fragment.decoration = decoration
        }
        return fragment
    }
}
