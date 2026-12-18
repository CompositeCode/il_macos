import Foundation
import ILDocModel

/// Markdown shortcuts (Tiptap's input rules): typing `# `, `- `, `1. `, `[ ] `, `> `, ```` ``` ````
/// or `---` at the start of a paragraph turns it into that block, and typing the closing
/// `**`, `*`, `_`, `` ` `` or `~~` of a span formats it. Pure: the bridge asks before applying a
/// keystroke and runs the result as one structural command (one undo step).
public enum InputRules {
    public enum Block: Equatable, Sendable {
        case heading(Int)
        case bulletList
        case orderedList(start: Int)
        case taskList(checked: Bool)
        case blockquote
        case codeBlock(language: String?)
        case horizontalRule
    }

    /// A block rule completed by typing `typed` with the caret after `before` (the textblock's
    /// text from its start). `blockType` is the textblock's node type.
    public static func block(before: String, typed: String, blockType: String) -> Block? {
        guard blockType == "paragraph" || blockType == "heading" else { return nil }
        let text = before + typed
        if let level = match(text, #"^(#{1,6}) $"#).flatMap({ $0.first?.count }) { return .heading(level) }
        guard blockType == "paragraph" else { return nil }
        if match(text, #"^[-+*] $"#) != nil { return .bulletList }
        if let n = match(text, #"^(\d{1,9})\. $"#)?.first.flatMap({ Int($0) }) { return .orderedList(start: n) }
        if let mark = match(text, #"^\[([ xX]?)\] $"#)?.first { return .taskList(checked: !mark.trimmingCharacters(in: .whitespaces).isEmpty) }
        if text == "> " { return .blockquote }
        if let groups = match(text, #"^```([A-Za-z0-9_+#.-]*)[ ]$"#) {
            let language = groups.first ?? ""
            return .codeBlock(language: language.isEmpty ? nil : language)
        }
        if text == "---" || text == "___ " || text == "*** " || text == "—-" { return .horizontalRule }
        return nil
    }

    /// Return after ```` ```lang ```` also makes a code block (as on the website).
    public static func codeFenceOnReturn(_ line: String, blockType: String) -> Block? {
        guard blockType == "paragraph", let groups = match(line, #"^```([A-Za-z0-9_+#.-]*)$"#) else { return nil }
        let language = groups.first ?? ""
        return .codeBlock(language: language.isEmpty ? nil : language)
    }

    public struct Inline: Equatable, Sendable {
        /// Range (in the textblock, UTF-16) of the whole match, delimiters included.
        public var range: Range<Int>
        public var text: String
        public var mark: String
    }

    /// An inline rule completed by typing `typed` after `before`. Code blocks have none.
    public static func inline(before: String, typed: String) -> Inline? {
        let text = before + typed
        let rules: [(String, String)] = [
            (#"(?:^|[\s(])(\*\*([^*\s](?:[^*]*[^*\s])?)\*\*)$"#, "bold"),
            (#"(?:^|[\s(])(__([^_\s](?:[^_]*[^_\s])?)__)$"#, "bold"),
            (#"(?:^|[\s(])(~~([^~\s](?:[^~]*[^~\s])?)~~)$"#, "strike"),
            (#"(?:^|[^`])(`([^`\s](?:[^`]*[^`\s])?)`)$"#, "code"),
            (#"(?:^|[\s(])(\*([^*\s](?:[^*]*[^*\s])?)\*)$"#, "italic"),
            (#"(?:^|[\s(])(_([^_\s](?:[^_]*[^_\s])?)_)$"#, "italic"),
        ]
        let ns = text as NSString
        for (pattern, mark) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let found = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
            let whole = found.range(at: 1), inner = found.range(at: 2)
            // `**bold*` + `*` must not end as italic: the bold rule runs first and wins.
            return Inline(range: whole.location..<NSMaxRange(whole), text: ns.substring(with: inner), mark: mark)
        }
        return nil
    }

    private static func match(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let found = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<max(found.numberOfRanges, 1)).map { i in
            let r = found.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}

extension EditorCommands {
    /// Applies a block input rule to the textblock at `pos.block`: the shortcut's text (everything
    /// before the caret) is removed and the block becomes the rule's block, keeping the rest.
    public static func applyBlockRule(_ root: inout PMNode, _ rule: InputRules.Block, at pos: TextPosition) -> TextPosition? {
        guard let block = root[path: pos.block], block.isTextblock else { return nil }
        let rest = Inline.split(block.children, at: pos.offset).1
        root.update(at: pos.block) { $0.content = rest.isEmpty ? nil : rest }
        let start = TextPosition(block: pos.block, offset: 0)
        switch rule {
        case .heading(let level):
            setBlockType(&root, "heading", attrs: ["level": .number(Double(level))], at: pos.block)
            return start
        case .bulletList:
            return toggleList(&root, .bulletList, at: start)
        case .orderedList(let n):
            guard let caret = toggleList(&root, .orderedList, at: start) else { return nil }
            if n != 1 { root.update(at: Array(pos.block)) { $0.attrs = ["start": .number(Double(n))] } }
            return caret
        case .taskList(let checked):
            guard let caret = toggleList(&root, .taskList, at: start) else { return nil }
            if checked, let item = enclosingItem(root, caret.block) { _ = toggleTask(&root, itemPath: item) }
            return caret
        case .blockquote:
            return toggleBlockquote(&root, at: start)
        case .codeBlock(let language):
            setBlockType(&root, "codeBlock", attrs: language.map { ["language": .string($0)] }, at: pos.block)
            return start
        case .horizontalRule:
            // `---` on its own: a rule, with the caret in the paragraph after it.
            guard let index = pos.block.last else { return nil }
            let parent = Array(pos.block.dropLast())
            let keep = rest.isEmpty ? [] : [PMNode(type: "paragraph", content: rest)]
            root.replace(at: pos.block, with: [PMNode(.horizontalRule)] + (keep.isEmpty ? [PMNode(type: "paragraph")] : keep))
            return TextPosition(block: parent + [index + 1], offset: 0)
        }
    }

    /// Applies an inline input rule completed at `caret` (the closing delimiter's last character
    /// is the keystroke, not yet in the block): the delimiters go, the text gets the mark.
    public static func applyInlineRule(_ root: inout PMNode, _ rule: InputRules.Inline, in path: [Int], caret: Int) -> TextPosition? {
        guard let block = root[path: path], block.isTextblock, block.type != "codeBlock" else { return nil }
        let end = min(caret, block.inlineLength)
        let (head, rest) = Inline.split(block.children, at: rule.range.lowerBound)
        let tail = Inline.split(rest, at: end - rule.range.lowerBound).1
        let marks = Inline.marks(at: rule.range.lowerBound + 1, in: block.children)
            .filter { rule.mark == "code" ? false : $0.type != "code" } + [PMMark(type: rule.mark)]
        root.update(at: path) { $0.content = PMNode(type: "x", content: head + [.text(rule.text, marks: marks)] + tail).normalized().children }
        return TextPosition(block: path, offset: rule.range.lowerBound + rule.text.utf16.count)
    }
}
