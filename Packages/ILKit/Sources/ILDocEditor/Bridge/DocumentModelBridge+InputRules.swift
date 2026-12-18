import AppKit
import ILDocModel

/// Markdown shortcuts while typing (`InputRules`). Backspace right after a shortcut undoes it and
/// leaves the typed characters, as Tiptap's `undoInputRule` does.
extension DocumentModelBridge {

    /// Block rules apply to paragraphs (and headings, for `#`) outside list items: an item must
    /// start with a paragraph, so the website's rules don't fire there either.
    func isRuleContext(_ block: [Int]) -> Bool {
        guard let parent = root[path: Array(block.dropLast())] else { return false }
        return !parent.isListItem || block.last != 0
    }

    /// Applies a shortcut completed by typing `typed` at `location`. Returns true if one applied
    /// (the keystroke itself is then not inserted).
    func applyInputRule(_ ref: LineRef, at location: Int, typed: String) -> Bool {
        guard !suppressInputRules, storedMarks == nil || typed != " ",
              case .textblock(let type) = ref.info.kind, type != "codeBlock" else { return false }
        let path = [ref.block] + ref.info.path
        guard let block = root[path: path] else { return false }
        let offset = location - ref.start
        let before = String(LineRenderer.plainText(block).utf16.prefix(offset)) ?? ""
        if isRuleContext(path), let rule = InputRules.block(before: before, typed: typed, blockType: type) {
            let pos = TextPosition(block: path, offset: offset)
            guard run({ EditorCommands.applyBlockRule(&$0, rule, at: pos) }) else { return false }
            lastInputRule = (selectedRange.location, typed, TextPosition(block: path, offset: offset))
            return true
        }
        if "*_`~".contains(typed), let rule = InputRules.inline(before: before, typed: typed),
           !before.contains(BlockRenderer.objectReplacement) {
            guard run({ EditorCommands.applyInlineRule(&$0, rule, in: path, caret: offset) }) else { return false }
            // The next characters aren't formatted: the mark ends at the closing delimiter.
            storedMarks = typingMarks(at: TextPosition(block: path, offset: rule.range.lowerBound), replacing: 0)
                .filter { $0.type != rule.mark }
            updateTypingAttributes()
            lastInputRule = (selectedRange.location, typed, TextPosition(block: path, offset: offset))
            return true
        }
        return false
    }

    /// Backspace straight after a shortcut: undo it and insert what was typed.
    func undoInputRule() -> Bool {
        guard let last = lastInputRule, selectedRange == NSRange(location: last.caret, length: 0), document.canUndo else {
            lastInputRule = nil
            return false
        }
        lastInputRule = nil
        document.undo()
        setCaret(last.before)
        suppressInputRules = true
        defer { suppressInputRules = false }
        textView.insertText(last.typed, replacementRange: textView.selectedRange())
        return true
    }
}
