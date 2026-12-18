import CYrs
import Foundation

/// Yjs relative positions (yrs "sticky indexes") for awareness cursors, in the JSON form
/// y-prosemirror publishes: `{"type": {...}, "item": {"client": n, "clock": n}, "assoc": 0}`.
extension YrsDocument {

    /// The relative position of a caret, anchored to the `Y.XmlText` run that holds it
    /// (y-prosemirror's `absolutePositionToRelativePosition` for text positions).
    public func relativePositionJSON(for position: TextPosition, assoc: Int8 = 0) throws -> String {
        var result: String?
        // yffi requires a write transaction to create a sticky index; it produces no update.
        _ = try transact { txn in
            let block = try element(at: position.block, txn.read)
            var offset = 0
            for node in try Self.children(of: block, txn.read) {
                switch node {
                case .text(let t):
                    let len = Self.textLength(t, txn.read)
                    // A caret before this run (right before an inline leaf) has no index in it: the
                    // index would be negative, and yffi aborts on out-of-range input.
                    if position.offset >= offset && position.offset <= offset + len {
                        guard let sticky = ysticky_index_from_index(t, txn.raw, UInt32(position.offset - offset), assoc) else {
                            throw YrsError.invalidRelativePosition
                        }
                        defer { ysticky_index_destroy(sticky) }
                        guard let json = ysticky_index_to_json(sticky) else { throw YrsError.invalidRelativePosition }
                        defer { ystring_destroy(json) }
                        result = String(cString: json)
                        return
                    }
                    offset += len
                case .element:
                    offset += 1
                }
            }
            throw YrsError.invalidPosition("no text run at \(position)")
        }
        guard let result else { throw YrsError.invalidRelativePosition }
        return result
    }

    /// Resolves a relative position (from a collaborator's awareness state) to a caret.
    public func resolveRelativePosition(json: String) throws -> TextPosition {
        guard let sticky = json.withCString({ ysticky_index_from_json($0) }) else { throw YrsError.invalidRelativePosition }
        defer { ysticky_index_destroy(sticky) }
        return try read { txn in
            var branch: UnsafeMutablePointer<Branch>?
            var index: UInt32 = 0
            ysticky_index_read(sticky, txn.raw, &branch, &index)
            guard let branch else { throw YrsError.invalidRelativePosition }
            guard let found = try locate(text: branch, in: fragment, path: [], txn) else { throw YrsError.invalidRelativePosition }
            return TextPosition(block: found.0, offset: found.1 + Int(index))
        }
    }

    /// Finds the block path and inline start offset of a `Y.XmlText` branch.
    private func locate(text target: UnsafeMutablePointer<Branch>, in branch: UnsafeMutablePointer<Branch>,
                        path: [Int], _ txn: ReadTransaction) throws -> ([Int], Int)? {
        var offset = 0
        for (i, node) in try Self.children(of: branch, txn).enumerated() {
            switch node {
            case .text(let t):
                if t == target { return (path, offset) }
                offset += Self.textLength(t, txn)
            case .element(let e):
                if let found = try locate(text: target, in: e, path: path + [i], txn) { return found }
                offset += 1
            }
        }
        return nil
    }
}
