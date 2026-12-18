import Foundation

/// Formatting toolbar actions (SPECIFICATION.md 7.3). Each inserts or toggles Markdown syntax.
public enum MarkdownAction: String, CaseIterable, Sendable, Identifiable {
    case heading1, heading2, heading3, bold, italic, strikethrough, inlineCode, link
    case quote, bulletList, numberedList, taskList, codeBlock, rule, table

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .inlineCode: "Inline Code"
        case .link: "Link"
        case .quote: "Quote"
        case .bulletList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .taskList: "Task List"
        case .codeBlock: "Code Block"
        case .rule: "Horizontal Rule"
        case .table: "Table"
        }
    }

    public var systemImage: String {
        switch self {
        case .heading1: "1.square"
        case .heading2: "2.square"
        case .heading3: "3.square"
        case .bold: "bold"
        case .italic: "italic"
        case .strikethrough: "strikethrough"
        case .inlineCode: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .quote: "text.quote"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .taskList: "checklist"
        case .codeBlock: "curlybraces"
        case .rule: "minus"
        case .table: "tablecells"
        }
    }
}

/// Pure text transforms behind the toolbar, on `NSRange` (UTF-16) selections like `NSTextView`'s.
public enum MarkdownFormatting {
    public struct Result: Equatable, Sendable {
        public var text: String
        public var selection: NSRange
    }

    public static func apply(_ action: MarkdownAction, to text: String, selection: NSRange) -> Result {
        switch action {
        case .bold: wrap(text, selection, "**", placeholder: "bold text")
        case .italic: wrap(text, selection, "*", placeholder: "italic text")
        case .strikethrough: wrap(text, selection, "~~", placeholder: "struck text")
        case .inlineCode: wrap(text, selection, "`", placeholder: "code")
        case .link: link(text, selection)
        case .heading1: heading(text, selection, level: 1)
        case .heading2: heading(text, selection, level: 2)
        case .heading3: heading(text, selection, level: 3)
        case .quote: prefixLines(text, selection) { _ in "> " }
        case .bulletList: prefixLines(text, selection) { _ in "- " }
        case .numberedList: prefixLines(text, selection) { "\($0 + 1). " }
        case .taskList: prefixLines(text, selection) { _ in "- [ ] " }
        case .codeBlock: block(text, selection) { "```\n\($0.isEmpty ? "code" : $0)\n```" }
        case .rule: block(text, selection) { $0.isEmpty ? "---" : "\($0)\n\n---" }
        case .table: block(text, selection) { _ in "| Column 1 | Column 2 |\n| --- | --- |\n|  |  |" }
        }
    }

    /// `![alt](url)` on its own line.
    public static func image(alt: String, url: String, in text: String, selection: NSRange) -> Result {
        block(text, selection) { _ in "![\(alt.replacingOccurrences(of: "]", with: ""))](\(url))" }
    }

    // MARK: Helpers

    static func wrap(_ text: String, _ selection: NSRange, _ marker: String, placeholder: String) -> Result {
        let ns = text as NSString
        let selected = ns.substring(with: selection)
        let m = (marker as NSString).length
        // Toggle off when the selection is already wrapped.
        if selection.location >= m, selection.location + selection.length + m <= ns.length,
           ns.substring(with: NSRange(location: selection.location - m, length: m)) == marker,
           ns.substring(with: NSRange(location: selection.location + selection.length, length: m)) == marker {
            let outer = NSRange(location: selection.location - m, length: selection.length + 2 * m)
            return Result(text: ns.replacingCharacters(in: outer, with: selected),
                          selection: NSRange(location: selection.location - m, length: selection.length))
        }
        if selected.count >= 2 * marker.count, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
            return Result(text: ns.replacingCharacters(in: selection, with: inner),
                          selection: NSRange(location: selection.location, length: (inner as NSString).length))
        }
        let body = selected.isEmpty ? placeholder : selected
        let inserted = marker + body + marker
        return Result(text: ns.replacingCharacters(in: selection, with: inserted),
                      selection: NSRange(location: selection.location + m, length: (body as NSString).length))
    }

    static func link(_ text: String, _ selection: NSRange) -> Result {
        let ns = text as NSString
        let selected = ns.substring(with: selection)
        let isURL = selected.hasPrefix("http://") || selected.hasPrefix("https://")
        let label = selected.isEmpty || isURL ? "link text" : selected
        let url = isURL ? selected : "https://"
        let inserted = "[\(label)](\(url))"
        let urlStart = selection.location + 1 + (label as NSString).length + 2
        return Result(text: ns.replacingCharacters(in: selection, with: inserted),
                      selection: isURL ? NSRange(location: selection.location + 1, length: (label as NSString).length)
                                       : NSRange(location: urlStart, length: (url as NSString).length))
    }

    static func lineRange(_ ns: NSString, _ selection: NSRange) -> NSRange {
        var range = ns.lineRange(for: selection)
        // Leave the final newline outside, so it isn't prefixed or duplicated.
        if range.length > 0, ns.character(at: range.location + range.length - 1) == 10 { range.length -= 1 }
        return range
    }

    static func heading(_ text: String, _ selection: NSRange, level: Int) -> Result {
        let ns = text as NSString
        let range = lineRange(ns, selection)
        let line = ns.substring(with: range)
        let stripped = line.replacing(/^#{1,6}\s+/, with: "")
        let prefix = String(repeating: "#", count: level) + " "
        let replacement = line.hasPrefix(prefix) ? stripped : prefix + stripped
        let delta = (replacement as NSString).length - (line as NSString).length
        return Result(text: ns.replacingCharacters(in: range, with: replacement),
                      selection: NSRange(location: max(range.location, selection.location + delta), length: selection.length))
    }

    static func prefixLines(_ text: String, _ selection: NSRange, prefix: (Int) -> String) -> Result {
        let ns = text as NSString
        let range = lineRange(ns, selection)
        let lines = ns.substring(with: range).components(separatedBy: "\n")
        let first = prefix(0)
        let pattern = first.hasPrefix("- [ ]") ? "- [ ] " : (first.hasPrefix("1.") ? nil : first)
        let allPrefixed = lines.allSatisfy { line in
            if let pattern { return line.hasPrefix(pattern) }
            return line.firstMatch(of: /^\d+\.\s/) != nil
        }
        let changed: [String] = lines.enumerated().map { index, line in
            if allPrefixed {
                if let pattern { return String(line.dropFirst(pattern.count)) }
                return line.replacing(/^\d+\.\s/, with: "")
            }
            return prefix(index) + line
        }
        let replacement = changed.joined(separator: "\n")
        return Result(text: ns.replacingCharacters(in: range, with: replacement),
                      selection: NSRange(location: range.location, length: (replacement as NSString).length))
    }

    /// Inserts a block on its own lines, with blank lines around it where needed.
    static func block(_ text: String, _ selection: NSRange, _ make: (String) -> String) -> Result {
        let ns = text as NSString
        let selected = ns.substring(with: selection)
        let body = make(selected)
        let before = ns.substring(to: selection.location)
        let after = ns.substring(from: selection.location + selection.length)
        let leading = before.isEmpty ? "" : (before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n"))
        let trailing = after.hasPrefix("\n") ? "" : "\n"
        let inserted = leading + body + trailing
        return Result(text: ns.replacingCharacters(in: selection, with: inserted),
                      selection: NSRange(location: selection.location + (leading as NSString).length, length: (body as NSString).length))
    }
}
