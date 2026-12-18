import AppKit
import ILDocModel

extension NSAttributedString.Key {
    /// `LineDecoration` on every character of a line: what `BlockLayoutFragment` draws in the
    /// margin (bullet, number, checkbox, quote bar, code background).
    static let ilDecoration = NSAttributedString.Key("il.decoration")
}

/// Fonts and colours. Semantic colours only, so Light/Dark and Increase Contrast just work.
public struct EditorTheme: Sendable {
    public var baseSize: CGFloat = NSFont.systemFontSize + 1
    public var listIndent: CGFloat = 26
    public var quoteIndent: CGFloat = 18
    public init() {}

    func font(for block: String, level: Int) -> NSFont {
        switch block {
        case "heading":
            let sizes: [CGFloat] = [26, 22, 18, 16, 14, 13]
            return .systemFont(ofSize: sizes[min(max(level, 1), 6) - 1], weight: level <= 3 ? .bold : .semibold)
        case "codeBlock":
            return .monospacedSystemFont(ofSize: baseSize - 1, weight: .regular)
        default:
            return .systemFont(ofSize: baseSize)
        }
    }

    func apply(marks: [PMMark], to attrs: inout [NSAttributedString.Key: Any], blockFont: NSFont) {
        var font = blockFont
        let names = Set(marks.map(\.type))
        if names.contains("code") {
            font = .monospacedSystemFont(ofSize: blockFont.pointSize - 1, weight: .regular)
            attrs[.backgroundColor] = NSColor.quaternaryLabelColor
        }
        if names.contains("bold") || names.contains("italic") {
            font = FontCache.font(font, bold: names.contains("bold"), italic: names.contains("italic"))
        }
        if names.contains("underline") { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if names.contains("strike") { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = marks.first(where: { $0.type == "link" }) {
            attrs[.foregroundColor] = NSColor.linkColor
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            if let href = link.attrs?["href"]?.stringValue { attrs[.toolTip] = href }
        }
        attrs[.font] = font
    }
}

/// `NSFontManager` conversions are slow; a 2 MB document has thousands of bold runs.
enum FontCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: NSFont] = [:]

    static func font(_ base: NSFont, bold: Bool, italic: Bool) -> NSFont {
        let key = "\(base.fontName)|\(base.pointSize)|\(bold)|\(italic)"
        if let hit = lock.withLock({ cache[key] }) { return hit }
        var font = base
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        lock.withLock { cache[key] = font }
        return font
    }
}

/// What the margin of one line shows. Equal decorations compare equal so restyling is cheap.
final class LineDecoration: NSObject {
    enum Marker: Equatable {
        case none
        case bullet(level: Int)
        case ordered(String)
        case task(checked: Bool)
    }

    let marker: Marker
    /// X of the line's content (the marker is drawn just left of it).
    let contentIndent: CGFloat
    /// X of each enclosing blockquote's bar.
    let quoteBars: [CGFloat]
    let isCode: Bool

    init(marker: Marker, contentIndent: CGFloat, quoteBars: [CGFloat], isCode: Bool) {
        self.marker = marker
        self.contentIndent = contentIndent
        self.quoteBars = quoteBars
        self.isCode = isCode
    }

    var isPlain: Bool { marker == .none && quoteBars.isEmpty && !isCode }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? LineDecoration else { return false }
        return marker == other.marker && contentIndent == other.contentIndent && quoteBars == other.quoteBars && isCode == other.isCode
    }
    override var hash: Int { contentIndent.hashValue ^ quoteBars.count }
}

/// One line of the buffer: a textblock, a block leaf, or (in the main editor) a whole table.
struct RenderedLine: Equatable {
    enum Kind: Equatable { case textblock(String), leaf(String), table }
    /// Path inside its top-level block (empty when the line is the top-level block itself).
    var path: [Int]
    /// Start relative to the top-level block's location.
    var offset: Int
    /// Content length, excluding the trailing "\n".
    var length: Int
    var kind: Kind
    var isTextblock: Bool { if case .textblock = kind { return true } else { return false } }
}

/// Supplies attachments (embeds, rules, images, tables); the bridge owns their lifetime.
@MainActor
protocol AttachmentFactory: AnyObject {
    func attachment(for node: PMNode, path: [Int]) -> NSTextAttachment
}

/// Renders top-level blocks of the y-prosemirror tree into attributed lines for TextKit 2. Same
/// buffer model as S-1 (`BlockRenderer`): one line per textblock ending in "\n", U+FFFC for leaves,
/// U+2028 for hard breaks and code-block newlines, so buffer offsets equal ProseMirror offsets.
@MainActor
struct LineRenderer {
    let theme: EditorTheme
    weak var attachments: AttachmentFactory?
    /// Tables render as one attachment line (main editor); cell editors render nested tables as text.
    var tablesAsUnits = true

    struct Context {
        var indent: CGFloat = 0
        var quoteBars: [CGFloat] = []
        var listLevel = 0
        var marker: LineDecoration.Marker = .none
    }

    func render(_ block: PMNode, topIndex: Int) -> (NSAttributedString, [RenderedLine]) {
        let out = NSMutableAttributedString()
        var lines: [RenderedLine] = []
        walk(block, path: [], context: Context(), topIndex: topIndex, out: out, lines: &lines)
        return (out, lines)
    }

    private func walk(_ node: PMNode, path: [Int], context: Context, topIndex: Int,
                      out: NSMutableAttributedString, lines: inout [RenderedLine]) {
        if node.isTextblock {
            let start = out.length
            out.append(textblock(node, context: context))
            lines.append(RenderedLine(path: path, offset: start, length: out.length - start, kind: .textblock(node.type)))
            out.append(newline(node, context: context))
            return
        }
        if node.isBlockLeaf || (tablesAsUnits && node.type == "table") {
            let start = out.length
            let attachment = attachments?.attachment(for: node, path: [topIndex] + path) ?? NSTextAttachment()
            var attrs = baseAttributes(block: node.type, level: 0, context: context)
            attrs[.attachment] = attachment
            out.append(NSAttributedString(string: BlockRenderer.objectReplacement, attributes: attrs))
            lines.append(RenderedLine(path: path, offset: start, length: 1, kind: node.type == "table" ? .table : .leaf(node.type)))
            out.append(NSAttributedString(string: "\n", attributes: baseAttributes(block: node.type, level: 0, context: context)))
            return
        }
        switch node.type {
        case "bulletList", "orderedList", "taskList":
            let start = Int(node.attrs?["start"]?.numberValue ?? 1)
            let style = node.attrs?["type"]?.stringValue
            for (i, item) in node.children.enumerated() {
                var inner = context
                inner.listLevel += 1
                inner.indent += theme.listIndent
                switch node.type {
                case "taskList": inner.marker = .task(checked: item.attrs?["checked"]?.boolValue ?? false)
                case "orderedList": inner.marker = .ordered(Self.ordinal(start + i, style: style))
                default: inner.marker = .bullet(level: context.listLevel)
                }
                walk(item, path: path + [i], context: inner, topIndex: topIndex, out: out, lines: &lines)
            }
        case "listItem", "taskItem":
            for (i, child) in node.children.enumerated() {
                var inner = context
                if i > 0 { inner.marker = .none }
                walk(child, path: path + [i], context: inner, topIndex: topIndex, out: out, lines: &lines)
            }
        case "blockquote":
            var inner = context
            inner.quoteBars.append(context.indent + 4)
            inner.indent += theme.quoteIndent
            for (i, child) in node.children.enumerated() {
                walk(child, path: path + [i], context: inner, topIndex: topIndex, out: out, lines: &lines)
            }
        default:
            // Tables inside a cell editor, rows, cells: their textblocks become lines.
            for (i, child) in node.children.enumerated() {
                walk(child, path: path + [i], context: context, topIndex: topIndex, out: out, lines: &lines)
            }
        }
    }

    static func ordinal(_ n: Int, style: String?) -> String {
        switch style {
        case "a": return Self.letters(n, upper: false) + "."
        case "A": return Self.letters(n, upper: true) + "."
        case "i": return Self.roman(n).lowercased() + "."
        case "I": return Self.roman(n) + "."
        default: return "\(n)."
        }
    }

    private static func letters(_ n: Int, upper: Bool) -> String {
        var n = max(n, 1), s = ""
        while n > 0 { n -= 1; s = String(UnicodeScalar(UInt8((upper ? 65 : 97) + n % 26))) + s; n /= 26 }
        return s
    }

    private static func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var n = max(n, 1), s = ""
        for (value, symbol) in table { while n >= value { s += symbol; n -= value } }
        return s
    }

    // MARK: Attributes

    func decoration(block: String, context: Context) -> LineDecoration {
        LineDecoration(marker: context.marker, contentIndent: context.indent, quoteBars: context.quoteBars, isCode: block == "codeBlock")
    }

    func baseAttributes(block: String, level: Int, context: Context) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        let codePad: CGFloat = block == "codeBlock" ? 10 : 0
        style.firstLineHeadIndent = context.indent + codePad
        style.headIndent = context.indent + codePad
        style.tailIndent = block == "codeBlock" ? -codePad : 0
        style.paragraphSpacing = context.listLevel > 0 ? 2 : 6
        style.paragraphSpacingBefore = block == "heading" ? 10 : 0
        style.lineHeightMultiple = 1.1
        return [
            .font: theme.font(for: block, level: level),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
            .ilDecoration: decoration(block: block, context: context),
        ]
    }

    func textblock(_ node: PMNode, context: Context) -> NSAttributedString {
        let level = Int(node.attrs?["level"]?.numberValue ?? 1)
        let base = baseAttributes(block: node.type, level: level, context: context)
        let blockFont = base[.font] as? NSFont ?? .systemFont(ofSize: theme.baseSize)
        let out = NSMutableAttributedString()
        for child in node.children {
            var attrs = base
            if child.isText {
                theme.apply(marks: child.marks ?? [], to: &attrs, blockFont: blockFont)
                var text = child.text ?? ""
                if node.type == "codeBlock" { text = text.replacingOccurrences(of: "\n", with: BlockRenderer.lineSeparator) }
                out.append(NSAttributedString(string: text, attributes: attrs))
            } else if child.type == "hardBreak" {
                out.append(NSAttributedString(string: BlockRenderer.lineSeparator, attributes: attrs))
            } else {
                attrs[.attachment] = attachments?.attachment(for: child, path: []) ?? NSTextAttachment()
                out.append(NSAttributedString(string: BlockRenderer.objectReplacement, attributes: attrs))
            }
        }
        return out
    }

    private func newline(_ node: PMNode, context: Context) -> NSAttributedString {
        let level = Int(node.attrs?["level"]?.numberValue ?? 1)
        return NSAttributedString(string: "\n", attributes: baseAttributes(block: node.type, level: level, context: context))
    }

    /// Attributes for characters typed at a caret inside `block` with `marks`.
    func typingAttributes(block: PMNode, marks: [PMMark], context: Context) -> [NSAttributedString.Key: Any] {
        let level = Int(block.attrs?["level"]?.numberValue ?? 1)
        var attrs = baseAttributes(block: block.type, level: level, context: context)
        let blockFont = attrs[.font] as? NSFont ?? .systemFont(ofSize: theme.baseSize)
        theme.apply(marks: marks, to: &attrs, blockFont: blockFont)
        return attrs
    }

    /// The buffer text of a textblock (what the line must contain).
    static func plainText(_ node: PMNode) -> String {
        node.children.map { child -> String in
            if child.isText {
                let text = child.text ?? ""
                return node.type == "codeBlock" ? text.replacingOccurrences(of: "\n", with: BlockRenderer.lineSeparator) : text
            }
            return child.type == "hardBreak" ? BlockRenderer.lineSeparator : BlockRenderer.objectReplacement
        }.joined()
    }
}
