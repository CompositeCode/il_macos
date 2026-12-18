import AppKit
import ILDocModel

/// Pasted RTF (TextEdit, Pages, Mail) → ProseMirror blocks: paragraphs, bulleted and numbered
/// lists from `NSTextList` (nested by depth), monospaced paragraphs as code blocks, and bold,
/// italic, underline, strikethrough, links and monospaced runs as marks.
public enum AttributedImporter {

    public static func blocks(fromRTF data: Data) -> [PMNode] {
        guard let string = NSAttributedString(rtf: data, documentAttributes: nil) else { return [] }
        return blocks(from: string)
    }

    public static func blocks(from string: NSAttributedString) -> [PMNode] {
        var blocks: [PMNode] = []
        var listStack: [(depth: Int, node: PMNode)] = []

        func closeLists(to depth: Int) {
            while let top = listStack.last, top.depth > depth {
                listStack.removeLast()
                if var parent = listStack.popLast() {
                    // Nest into the parent's last item.
                    var items = parent.node.children
                    var last = items.removeLast()
                    last.content = last.children + [top.node]
                    items.append(last)
                    parent.node.content = items
                    listStack.append(parent)
                } else {
                    blocks.append(top.node)
                }
            }
        }

        let ns = string.string as NSString
        var location = 0
        while location < ns.length {
            let paragraphRange = ns.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(paragraphRange)
            var range = paragraphRange
            while range.length > 0, let last = ns.substring(with: NSRange(location: NSMaxRange(range) - 1, length: 1)).unicodeScalars.first,
                  CharacterSet.newlines.contains(last) { range.length -= 1 }
            let style = string.attribute(.paragraphStyle, at: paragraphRange.location, effectiveRange: nil) as? NSParagraphStyle
            let lists = style?.textLists ?? []
            if lists.isEmpty {
                closeLists(to: 0)
                if range.length == 0 { continue }
                if isMonospaced(string, range) {
                    let text = ns.substring(with: range)
                    if let last = blocks.last, last.type == "codeBlock" {
                        blocks[blocks.count - 1].content = [.text((last.textContent) + "\n" + text)]
                    } else {
                        blocks.append(PMNode(type: "codeBlock", content: [.text(text)]))
                    }
                } else {
                    blocks.append(PMNode(type: "paragraph", content: inline(string, range)))
                }
                continue
            }
            // List paragraphs start with "\t<marker>\t".
            var content = range
            let text = ns.substring(with: range)
            if text.hasPrefix("\t"), let second = text.dropFirst().firstIndex(of: "\t") {
                let skip = text.utf16.distance(from: text.utf16.startIndex, to: second.samePosition(in: text.utf16)!) + 1
                content = NSRange(location: range.location + skip, length: max(range.length - skip, 0))
            }
            let depth = lists.count
            let ordered = !(lists.last?.markerFormat.rawValue.contains("disc") ?? true)
                && !(lists.last?.markerFormat.rawValue.contains("circle") ?? true)
                && !(lists.last?.markerFormat.rawValue.contains("square") ?? true)
                && !(lists.last?.markerFormat.rawValue.contains("hyphen") ?? true)
            closeLists(to: depth)
            let item = PMNode(type: "listItem", content: [PMNode(type: "paragraph", content: inline(string, content))])
            if let top = listStack.last, top.depth == depth {
                listStack[listStack.count - 1].node.content = top.node.children + [item]
            } else {
                while (listStack.last?.depth ?? 0) < depth - 1 {
                    // A skipped level: an empty item holds the deeper list.
                    let d = (listStack.last?.depth ?? 0) + 1
                    listStack.append((d, PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [PMNode(type: "paragraph")])])))
                }
                let type = ordered ? "orderedList" : "bulletList"
                let start = ordered ? max(lists.last?.startingItemNumber ?? 1, 1) : 1
                listStack.append((depth, PMNode(type: type, attrs: ordered ? ["start": .number(Double(start))] : nil, content: [item])))
            }
        }
        closeLists(to: 0)
        var doc = PMNode(type: "doc", content: blocks)
        Normalizer.normalize(&doc)
        return doc.normalized().children
    }

    private static func isMonospaced(_ string: NSAttributedString, _ range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        var all = true
        string.enumerateAttribute(.font, in: range) { value, _, stop in
            if !((value as? NSFont)?.isFixedPitch ?? false) { all = false; stop.pointee = true }
        }
        return all
    }

    static func inline(_ string: NSAttributedString, _ range: NSRange) -> [PMNode] {
        var out: [PMNode] = []
        string.enumerateAttributes(in: range) { attrs, run, _ in
            var text = (string.string as NSString).substring(with: run)
            text = text.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !text.isEmpty else { return }
            var marks: [PMMark] = []
            if let font = attrs[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                if font.isFixedPitch { marks = [PMMark(type: "code")] }
                else {
                    if traits.contains(.bold) { marks.append(PMMark(type: "bold")) }
                    if traits.contains(.italic) { marks.append(PMMark(type: "italic")) }
                }
            }
            if marks.first?.type != "code" {
                if (attrs[.underlineStyle] as? Int ?? 0) != 0, attrs[.link] == nil { marks.append(PMMark(type: "underline")) }
                if (attrs[.strikethroughStyle] as? Int ?? 0) != 0 { marks.append(PMMark(type: "strike")) }
                if let link = (attrs[.link] as? URL)?.absoluteString ?? (attrs[.link] as? String) {
                    marks.append(EditorCommands.linkMark(href: link))
                }
            }
            let lines = text.components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                if i > 0 { out.append(PMNode(.hardBreak)) }
                if !line.isEmpty { out.append(.text(line, marks: marks)) }
            }
        }
        return PMNode(type: "x", content: out).normalized().children
    }
}
