import AppKit
import ILDocModel

/// Writing Tools (and any replacement of several lines by the same number of lines, such as
/// Find & Replace All or a multi-paragraph autocorrection) keeps the structure: each line is
/// diffed against its replacement and only the changed middle is rewritten, so block types,
/// list items and the marks outside the rewritten words survive. While Writing Tools is active,
/// collaborators' changes wait, as they do during an input method's composition.
extension DocumentModelBridge {

    /// Returns false when the replacement doesn't line up with the lines it replaces.
    func lineWiseReplace(_ range: NSRange, with text: String) -> Bool {
        guard range.length > 0, let first = lineRef(at: range.location), let last = lineRef(at: NSMaxRange(range)) else { return false }
        let replacement = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard replacement.count > 1 else { return false }
        var refs: [LineRef] = []
        var b = first.block, l = first.line
        while true {
            let info = blocks[b].lines[l]
            refs.append(LineRef(block: b, line: l, start: blocks[b].location + info.offset, info: info))
            if b == last.block && l == last.line { break }
            l += 1
            if l >= blocks[b].lines.count { b += 1; l = 0 }
            if b >= blocks.count || refs.count > replacement.count { return false }
        }
        guard refs.count == replacement.count else { return false }
        struct Edit { var path: [Int]; var from: Int; var to: Int; var text: String; var lineEnd: Int }
        var edits: [Edit] = []
        for (i, ref) in refs.enumerated() {
            guard case .textblock(let type) = ref.info.kind, type != "codeBlock" else { return false }
            let path = [ref.block] + ref.info.path
            guard let node = root[path: path] else { return false }
            let from = i == 0 ? range.location - ref.start : 0
            let to = i == refs.count - 1 ? NSMaxRange(range) - ref.start : ref.info.length
            guard from >= 0, to <= ref.info.length, from <= to else { return false }
            let old = Array(LineRenderer.plainText(node).utf16)[from..<to]
            let new = Array(replacement[i].utf16)
            var prefix = 0
            while prefix < min(old.count, new.count), old[old.startIndex + prefix] == new[prefix] { prefix += 1 }
            var suffix = 0
            while suffix < min(old.count, new.count) - prefix, old[old.endIndex - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
            let middle = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
            edits.append(Edit(path: path, from: from + prefix, to: to - suffix, text: middle,
                              lineEnd: (i == 0 ? range.location - ref.start : 0) + Inline.size(Self.inlineNodes(replacement[i], marks: []))))
        }
        return run { root in
            for edit in edits {
                root.update(at: edit.path) { block in
                    let marks = Inline.marks(at: edit.to > edit.from ? edit.from + 1 : edit.from, in: block.children)
                    var content = Inline.delete(block.children, from: edit.from, to: edit.to)
                    let inserted = Self.inlineNodes(edit.text, marks: marks)
                    if !inserted.isEmpty { content = Inline.insert(inserted, into: content, at: edit.from) }
                    block.content = content.isEmpty ? nil : content
                }
            }
            guard let lastEdit = edits.last else { return nil }
            return TextPosition(block: lastEdit.path, offset: lastEdit.lineEnd)
        }
    }

    /// Text with line separators (hard breaks) as inline nodes; attachment characters dropped.
    static func inlineNodes(_ text: String, marks: [PMMark]) -> [PMNode] {
        var out: [PMNode] = []
        let parts = text.replacingOccurrences(of: BlockRenderer.objectReplacement, with: "").components(separatedBy: BlockRenderer.lineSeparator)
        for (i, part) in parts.enumerated() {
            if i > 0 { out.append(PMNode(.hardBreak)) }
            if !part.isEmpty { out.append(.text(part, marks: marks)) }
        }
        return out
    }

    /// Writing Tools finished: apply collaborators' changes that waited.
    func writingToolsDidEnd() {
        document.compositionDidEnd()
    }
}

extension DocumentModelBridge {
    public func textViewWritingToolsWillBegin(_ textView: NSTextView) {}

    public func textViewWritingToolsDidEnd(_ textView: NSTextView) {
        writingToolsDidEnd()
    }
}
