import CYrs
import Foundation

// D-22 gate additions: what a TextKit 2 editor needs beyond the S-1 edit set.
//
// Structural commands (split list item, join, indent, tables, paste) are computed as pure
// ProseMirror-tree transforms in ILDocEditor and written here with `replaceChildren`, which
// writes only the difference, the way y-prosemirror's `updateYFragment` syncs a ProseMirror
// transaction into Yjs. Unchanged elements and text runs keep their Yjs identity, so
// collaborators' concurrent edits inside them and their relative positions survive.

extension YrsDocument {

    // MARK: Reading parts of the tree

    /// The node at a child-index path (`[]` is the `doc`).
    public func node(at path: [Int]) throws -> PMNode {
        try read { txn in
            if path.isEmpty {
                return PMNode(type: "doc", content: try Self.children(of: fragment, txn).flatMap { try Self.pmNodes(for: $0, txn) })
                    .normalized()
            }
            let element = try element(at: path, txn)
            guard let node = try Self.pmNodes(for: .element(element), txn).first else {
                throw YrsError.invalidPosition("no node at \(path)")
            }
            return node.normalized()
        }
    }

    /// Children of the element at `path` (`[]` is the root fragment), as normalized nodes.
    public func children(at path: [Int]) throws -> [PMNode] {
        try read { txn in
            let element = try element(at: path, txn)
            return try Self.children(of: element, txn).flatMap { try Self.pmNodes(for: $0, txn) }.map { $0.normalized() }
        }
    }

    public func childCount(at path: [Int]) throws -> Int {
        try read { txn in Int(yxmlelem_child_len(try element(at: path, txn), txn.raw)) }
    }

    // MARK: Text

    /// Replaces `length` inline units at `offset` with `text` (marks exactly `marks`) in one
    /// transaction: one keystroke, one autocorrection or one IME commit is one update.
    public func replaceText(in blockPath: [Int], from offset: Int, length: Int, with text: String,
                            marks: [PMMark]) throws -> Data? {
        if length == 0 && text.isEmpty { return nil }
        return try transact { txn in
            let block = try element(at: blockPath, txn.read)
            guard let type = DocSchema.Node(rawValue: Self.tag(of: block)), type.isTextblock else {
                throw YrsError.invalidPosition("\(blockPath) is not a textblock")
            }
            var kids = try Self.inlineRuns(of: block, txn.read)
            let total = kids.last.map { $0.start + $0.length } ?? 0
            guard offset >= 0, length >= 0, offset + length <= total else {
                throw YrsError.invalidPosition("range \(offset)+\(length) outside 0...\(total)")
            }
            if length > 0 {
                let end = offset + length
                for kid in kids.reversed() {
                    let lo = max(offset, kid.start), hi = min(end, kid.start + kid.length)
                    guard lo < hi else { continue }
                    if kid.isText {
                        yxmltext_remove_range(kid.branch, txn.raw, UInt32(lo - kid.start), UInt32(hi - lo))
                    } else {
                        yxmlelem_remove_range(block, txn.raw, UInt32(kid.childIndex), 1)
                    }
                }
                kids = try Self.inlineRuns(of: block, txn.read)
            }
            guard !text.isEmpty else { return }
            let effective = type.allowsMarks ? marks : []
            if let run = kids.first(where: { $0.isText && offset >= $0.start && offset <= $0.start + $0.length }) {
                Self.insertText(text, marks: effective, into: run.branch, at: offset - run.start, txn)
                return
            }
            let childIndex = kids.first(where: { $0.start >= offset })?.childIndex ?? kids.count
            let newText: UnsafeMutablePointer<Branch> = yxmlelem_insert_text(block, txn.raw, UInt32(childIndex))
            Self.insertText(text, marks: effective, into: newText, at: 0, txn)
        }
    }

    struct InlineRun {
        var branch: UnsafeMutablePointer<Branch>
        var isText: Bool
        var start: Int
        var length: Int
        var childIndex: Int
    }

    static func inlineRuns(of block: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) throws -> [InlineRun] {
        var offset = 0
        return try children(of: block, txn).enumerated().map { index, node in
            let run: InlineRun
            switch node {
            case .text(let t): run = InlineRun(branch: t, isText: true, start: offset, length: textLength(t, txn), childIndex: index)
            case .element(let e): run = InlineRun(branch: e, isText: false, start: offset, length: 1, childIndex: index)
            }
            offset += run.length
            return run
        }
    }

    // MARK: Diff writer (y-prosemirror `updateYFragment`)

    /// Makes children `range` of the element at `parentPath` equal to `nodes`, writing only the
    /// difference in one transaction. `nil` when nothing changed.
    @discardableResult
    public func replaceChildren(of parentPath: [Int], range: Range<Int>, with nodes: [PMNode]) throws -> Data? {
        try transact { txn in
            let parent = try element(at: parentPath, txn.read)
            let count = Int(yxmlelem_child_len(parent, txn.raw))
            guard range.lowerBound >= 0, range.upperBound <= count else {
                throw YrsError.invalidPosition("children \(range) outside 0..<\(count) at \(parentPath)")
            }
            let all = try Self.children(of: parent, txn.read)
            try Self.syncChildren(parent, existing: Array(all[range]), base: range.lowerBound,
                                  to: nodes.map { $0.normalized() }, txn)
        }
    }

    /// One Y child (element or text run) and its ProseMirror counterpart group.
    private enum PGroup {
        case text([PMNode])
        case node(PMNode)
    }

    private static func groups(_ nodes: [PMNode]) -> [PGroup] {
        var out: [PGroup] = []
        for node in nodes {
            if node.isText {
                if case .text(let run)? = out.last { out[out.count - 1] = .text(run + [node]) } else { out.append(.text([node])) }
            } else {
                out.append(.node(node))
            }
        }
        return out
    }

    private static func equal(_ y: YNode, _ yPM: [PMNode], _ p: PGroup) -> Bool {
        switch (y, p) {
        case (.text, .text(let run)): return PMNode(type: "x", content: yPM).normalized() == PMNode(type: "x", content: run).normalized()
        case (.element, .node(let node)): return yPM.first == node
        default: return false
        }
    }

    private static func syncChildren(_ parent: UnsafeMutablePointer<Branch>, existing: [YNode], base: Int,
                                     to nodes: [PMNode], _ txn: WriteTransaction) throws {
        let y = existing
        let yPM = try y.map { try pmNodes(for: $0, txn.read).map { $0.normalized() } }
        let p = groups(nodes)
        var left = 0, right = 0
        while left < min(y.count, p.count), equal(y[left], yPM[left], p[left]) { left += 1 }
        while right < min(y.count, p.count) - left, equal(y[y.count - 1 - right], yPM[y.count - 1 - right], p[p.count - 1 - right]) {
            right += 1
        }
        // The current Y children of the window being rewritten (indexes shift as we go).
        var window = Array(y[left..<(y.count - right)])
        var pMid = Array(p[left..<(p.count - right)])
        var at = base + left
        // Update matching children in place where possible (same element name, or text↔text).
        while !window.isEmpty, !pMid.isEmpty {
            let yl = window[0], pl = pMid[0]
            switch (yl, pl) {
            case (.text(let t), .text(let run)):
                syncText(t, to: run, txn)
            case (.element(let e), .node(let node)) where tag(of: e) == node.type:
                try syncElement(e, to: node, txn)
            default:
                // Try the right end before replacing (y-prosemirror's `updateRight`).
                if case .element(let er) = window[window.count - 1], case .node(let nr) = pMid[pMid.count - 1],
                   tag(of: er) == nr.type, window.count > 1 || pMid.count > 1 {
                    try syncElement(er, to: nr, txn)
                    window.removeLast(); pMid.removeLast()
                    continue
                }
                yxmlelem_remove_range(parent, txn.raw, UInt32(at), 1)
                insert(flatten([pl]), into: parent, at: at, txn)
            }
            window.removeFirst(); pMid.removeFirst()
            at += 1
        }
        if !window.isEmpty {
            yxmlelem_remove_range(parent, txn.raw, UInt32(at), UInt32(window.count))
        }
        if !pMid.isEmpty {
            insert(flatten(pMid), into: parent, at: at, txn)
        }
    }

    private static func flatten(_ groups: [PGroup]) -> [PMNode] {
        groups.flatMap { group -> [PMNode] in
            switch group {
            case .text(let run): return run
            case .node(let node): return [node]
            }
        }
    }

    private static func syncElement(_ element: UnsafeMutablePointer<Branch>, to node: PMNode, _ txn: WriteTransaction) throws {
        let current = attributes(of: element, txn.read)
        let wanted = (node.attrs ?? [:]).filter { !$0.value.isNull }
        for (key, value) in wanted.sorted(by: { $0.key < $1.key }) where current[key] != value {
            setAttribute(key, value, on: element, txn)
        }
        for key in current.keys.sorted() where wanted[key] == nil {
            setAttribute(key, .null, on: element, txn)
        }
        let kids = try children(of: element, txn.read)
        try syncChildren(element, existing: kids, base: 0, to: node.children, txn)
    }

    /// Text run → ProseMirror text nodes: one delete + insert at the common prefix/suffix
    /// (surrogate-safe), then formatting only where the marks differ.
    private static func syncText(_ text: UnsafeMutablePointer<Branch>, to run: [PMNode], _ txn: WriteTransaction) {
        let chunks = chunks(of: text, txn.read)
        var yUnits: [UInt16] = [], yMarks: [[PMMark]] = []
        for chunk in chunks {
            let units = Array(chunk.text.utf16)
            let marks = marks(fromYAttributes: chunk.attributes).sorted { $0.type < $1.type }
            yUnits += units
            yMarks += Array(repeating: marks, count: units.count)
        }
        var pUnits: [UInt16] = [], pMarks: [[PMMark]] = []
        for node in run {
            let units = Array((node.text ?? "").utf16)
            pUnits += units
            pMarks += Array(repeating: (node.marks ?? []).sorted { $0.type < $1.type }, count: units.count)
        }
        var prefix = 0
        while prefix < min(yUnits.count, pUnits.count), yUnits[prefix] == pUnits[prefix] { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(yUnits[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < min(yUnits.count, pUnits.count) - prefix,
              yUnits[yUnits.count - 1 - suffix] == pUnits[pUnits.count - 1 - suffix] { suffix += 1 }
        if suffix > 0, UTF16.isTrailSurrogate(pUnits[pUnits.count - suffix]) { suffix -= 1 }
        let removed = yUnits.count - prefix - suffix
        if removed > 0 { yxmltext_remove_range(text, txn.raw, UInt32(prefix), UInt32(removed)) }
        // Insert the middle in segments of equal marks.
        var i = prefix
        let insertEnd = pUnits.count - suffix
        while i < insertEnd {
            var j = i
            while j < insertEnd, pMarks[j] == pMarks[i] { j += 1 }
            insertText(String(decoding: pUnits[i..<j], as: UTF16.self), marks: pMarks[i], into: text, at: i, txn)
            i = j
        }
        // Marks after the edit vs wanted: format the differing runs.
        let after = Array(yMarks[0..<prefix]) + Array(pMarks[prefix..<insertEnd]) + Array(yMarks[(yUnits.count - suffix)...])
        var k = 0
        while k < pUnits.count {
            guard after[k] != pMarks[k] else { k += 1; continue }
            var e = k
            while e < pUnits.count, after[e] != pMarks[e], pMarks[e] == pMarks[k] { e += 1 }
            var attrs: [String: JSONValue] = [:]
            for mark in DocSchema.Mark.allCases { attrs[mark.rawValue] = .null }
            for mark in pMarks[k] { attrs[mark.type] = mark.yValue }
            format(text, from: k, length: e - k, attributes: attrs, txn)
            k = e
        }
    }

    // MARK: Relative positions anywhere in a textblock

    /// Like `relativePositionJSON(for:)`, but also works in an empty block or next to an inline
    /// leaf, where y-prosemirror anchors to the element and a child index.
    public func anchorJSON(for position: TextPosition, assoc: Int8 = 0) throws -> String {
        if let json = try? relativePositionJSON(for: position, assoc: assoc) { return json }
        var result: String?
        _ = try transact { txn in
            let block = try element(at: position.block, txn.read)
            let runs = try Self.inlineRuns(of: block, txn.read)
            let index = runs.filter { $0.start + $0.length <= position.offset }.count
            guard let sticky = ysticky_index_from_index(block, txn.raw, UInt32(index), assoc) else { throw YrsError.invalidRelativePosition }
            defer { ysticky_index_destroy(sticky) }
            guard let json = ysticky_index_to_json(sticky) else { throw YrsError.invalidRelativePosition }
            defer { ystring_destroy(json) }
            result = String(cString: json)
        }
        guard let result else { throw YrsError.invalidRelativePosition }
        return result
    }

    /// Resolves a relative position made by `anchorJSON`, `relativePositionJSON` or a
    /// collaborator. Walks up from the anchored branch (O(depth × siblings)).
    public func resolveAnchor(json: String) throws -> TextPosition {
        guard let sticky = json.withCString({ ysticky_index_from_json($0) }) else { throw YrsError.invalidRelativePosition }
        defer { ysticky_index_destroy(sticky) }
        return try read { txn in
            var branch: UnsafeMutablePointer<Branch>?
            var index: UInt32 = 0
            ysticky_index_read(sticky, txn.raw, &branch, &index)
            guard let branch else { throw YrsError.invalidRelativePosition }
            if branch == fragment { throw YrsError.invalidRelativePosition }
            guard let path = try path(of: branch, txn) else { throw YrsError.invalidRelativePosition }
            if Int32(ytype_kind(branch)) == Y_XML_TEXT {
                // Anchored in a text run: the path ends with the run's index in its textblock.
                let blockPath = Array(path.dropLast())
                let runs = try Self.inlineRuns(of: try element(at: blockPath, txn), txn)
                guard let run = runs.first(where: { $0.branch == branch }) else { throw YrsError.invalidRelativePosition }
                return TextPosition(block: blockPath, offset: run.start + Int(index))
            }
            // Anchored to the textblock element: the index counts its children.
            let runs = try Self.inlineRuns(of: branch, txn)
            return TextPosition(block: path, offset: runs.prefix(Int(index)).reduce(0) { $0 + $1.length })
        }
    }

    /// Child-index path of an XML branch, or nil when it's been deleted.
    func path(of branch: UnsafeMutablePointer<Branch>, _ txn: ReadTransaction) throws -> [Int]? {
        var path: [Int] = []
        var current = branch
        while current != fragment {
            guard let parent = yxmlelem_parent(current) else { return nil }
            var index = 0
            var found = false
            for child in try Self.children(of: parent, txn) {
                if child.branch == current { found = true; break }
                index += 1
            }
            guard found else { return nil }
            path.insert(index, at: 0)
            current = parent
        }
        return path
    }
}

// MARK: - Undo

/// yrs `UndoManager` over the root fragment, tracking only `document.localOrigin`: undo reverts
/// your own changes and never a collaborator's, as y-prosemirror's `yUndoPlugin` does.
public final class YrsUndoManager {
    private let manager: UnsafeMutablePointer<YUndoManager>
    private unowned let document: YrsDocument

    public init(document: YrsDocument, captureTimeout: Duration = .milliseconds(500)) {
        precondition(document.localOrigin != nil, "set localOrigin before tracking undo")
        self.document = document
        var options = YUndoManagerOptions(capture_timeout_millis: Int32(captureTimeout.components.seconds * 1000
                                                                        + captureTimeout.components.attoseconds / 1_000_000_000_000_000))
        guard let created = yundo_manager(&options) else { preconditionFailure("yundo_manager returned nil") }
        manager = created
        yundo_manager_add_scope(manager, document.doc, document.fragment)
        let origin = document.localOrigin ?? ""
        origin.withCString { yundo_manager_add_origin(manager, UInt32(strlen($0)), $0) }
    }

    deinit { yundo_manager_destroy(manager) }

    public var canUndo: Bool { yundo_manager_undo_stack_len(manager) > 0 }
    public var canRedo: Bool { yundo_manager_redo_stack_len(manager) > 0 }

    /// Ends the current capture group (the next change starts a new undo step).
    public func stopCapturing() { yundo_manager_stop(manager) }

    /// Undoes the last local step; returns the update to send (`nil` if nothing changed).
    public func undo() -> Data? { document.capturingUpdate { yundo_manager_undo(manager) != 0 } }
    public func redo() -> Data? { document.capturingUpdate { yundo_manager_redo(manager) != 0 } }
}
