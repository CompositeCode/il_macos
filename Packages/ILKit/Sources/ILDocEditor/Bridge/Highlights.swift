import AppKit
import ILDocModel

/// Comment highlights (spec 7.4): the first exact match of each open comment's quote is
/// highlighted; a click on it focuses the thread. Drawn as TextKit 2 rendering attributes, like
/// collaborators' selections, so they never touch the text storage (and never the model).
extension DocumentModelBridge {
    static let commentHighlight = NSColor.systemYellow.withAlphaComponent(0.3)

    /// Sets the quotes to highlight (`id`, `quote`). Recomputed after every change.
    public func setCommentQuotes(_ quotes: [(id: String, quote: String)]) {
        commentQuotes = quotes.filter { !$0.quote.isEmpty }
        refreshCommentHighlights()
    }

    /// The comment ids whose quote was found, with their buffer ranges.
    public var highlightedComments: [(id: String, range: NSRange)] { commentRanges }

    func refreshCommentHighlights() {
        let buffer = storage.string.replacingOccurrences(of: BlockRenderer.lineSeparator, with: "\n") as NSString
        commentRanges = commentQuotes.compactMap { item in
            let found = buffer.range(of: item.quote)
            return found.location == NSNotFound ? nil : (item.id, found)
        }
        redrawHighlights()
    }

    /// The comment whose highlight covers `characterIndex`, if any.
    public func comment(atCharacterIndex index: Int) -> String? {
        commentRanges.first { NSLocationInRange(index, $0.range) }?.id
    }

    /// Re-applies comment highlights and remote selections (both are rendering attributes).
    func redrawHighlights() {
        guard let layout = textView.textLayoutManager else { return }
        layout.removeRenderingAttribute(.backgroundColor, for: layout.documentRange)
        for item in commentRanges where NSMaxRange(item.range) <= storage.length {
            if let range = textRange(item.range) {
                layout.addRenderingAttribute(.backgroundColor, value: Self.commentHighlight, for: range)
            }
        }
        for selection in remoteSelections where NSMaxRange(selection.range) <= storage.length {
            if let range = textRange(selection.range) {
                layout.addRenderingAttribute(.backgroundColor, value: selection.color, for: range)
            }
        }
    }
}
