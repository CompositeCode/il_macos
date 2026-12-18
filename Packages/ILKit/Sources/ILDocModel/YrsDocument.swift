import CYrs
import Foundation

public enum YrsError: Error, Equatable, Sendable {
    /// `ytransaction_apply` rejected the bytes (yffi error code).
    case invalidUpdate(code: UInt8)
    /// A write or read transaction could not be opened (another one is still open).
    case transactionUnavailable
    /// A path or offset doesn't point at what the operation needs. Checked in Swift before any
    /// FFI call: yffi panics (and so aborts the process) on out-of-range indexes.
    case invalidPosition(String)
    case invalidRelativePosition
}

/// Owns one yrs `Doc` through the yffi C API, configured like Yjs in a browser (UTF-16 offsets).
///
/// Not thread-safe and not `Sendable`: confine an instance to one actor (the document's
/// `DocumentModelBridge`, on the main actor next to TextKit).
public final class YrsDocument {
    let doc: UnsafeMutablePointer<YDoc>
    let fragment: UnsafeMutablePointer<Branch>
    private let sink = UpdateSink()
    /// Which top-level children changed (`trackingTopLevelChanges`), fed by a deep observer.
    let changes = TopLevelChanges()
    /// Origin attached to local write transactions. `YrsUndoManager` tracks only this origin, so
    /// undo reverts your own changes and never a collaborator's (y-prosemirror's `yUndoPlugin`).
    public var localOrigin: String?

    /// - Parameter clientID: Yjs client ID. Leave `nil` for a random one (production); tests fix
    ///   it so concurrent-insert ordering is reproducible.
    public init(clientID: UInt64? = nil) {
        var options = yoptions()
        if let clientID { options.id = clientID }
        options.flags |= UInt8(Y_OFFSET_UTF16)
        let newDoc: UnsafeMutablePointer<YDoc> = ydoc_new_with_options(options)
        doc = newDoc
        fragment = DocSchema.rootFragment.withCString { yxmlfragment(newDoc, $0) }
        guard let txn = ydoc_write_transaction(doc, 0, nil) else { preconditionFailure("fresh doc is locked") }
        let state = Unmanaged.passUnretained(sink).toOpaque()
        "il.updates".withCString { key in
            ytransaction_observe_updates_v1(txn, UInt32(strlen(key)), key, state) { state, len, bytes in
                guard let state, let bytes, len > 0 else { return }
                Unmanaged<UpdateSink>.fromOpaque(state).takeUnretainedValue()
                    .receive(Data(bytes: bytes, count: Int(len)))
            }
        }
        ytransaction_commit(txn)
        observeTopLevelChanges()
    }

    /// Creates a document from a `GET /v1/documents/{id}/state` body.
    public convenience init(state: Data, clientID: UInt64? = nil) throws {
        self.init(clientID: clientID)
        try apply(update: state)
    }

    deinit { ydoc_destroy(doc) }

    public var clientID: UInt64 { ydoc_id(doc) }

    // MARK: Transactions

    /// Runs `body` in one write transaction and returns the v1 update it produced (`nil` if it
    /// changed nothing). This is what goes to `POST /v1/documents/{id}/updates`.
    @discardableResult
    public func transact(_ body: (WriteTransaction) throws -> Void) throws -> Data? {
        let opened: OpaquePointer?
        if let localOrigin {
            opened = localOrigin.withCString { ydoc_write_transaction(doc, UInt32(strlen($0)), $0) }
        } else {
            opened = ydoc_write_transaction(doc, 0, nil)
        }
        guard let txn = opened else { throw YrsError.transactionUnavailable }
        sink.begin()
        do {
            try body(WriteTransaction(raw: txn))
        } catch {
            // yrs has no rollback: whatever ran before the throw is committed. Callers validate
            // before mutating so this only happens on programming errors.
            ytransaction_commit(txn)
            _ = sink.end()
            throw error
        }
        ytransaction_commit(txn)
        return sink.end()
    }

    func read<T>(_ body: (ReadTransaction) throws -> T) throws -> T {
        guard let txn = ydoc_read_transaction(doc) else { throw YrsError.transactionUnavailable }
        defer { ytransaction_commit(txn) }
        return try body(ReadTransaction(raw: txn))
    }

    // MARK: Updates

    /// Applies a remote or loaded v1 update (`/state`, `doc.update`). Idempotent.
    public func apply(update: Data) throws {
        guard let txn = ydoc_write_transaction(doc, 0, nil) else { throw YrsError.transactionUnavailable }
        let code = update.withUnsafeBytes { raw -> UInt8 in
            let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self)
            return ytransaction_apply(txn, base, UInt32(update.count))
        }
        ytransaction_commit(txn)
        if code != 0 { throw YrsError.invalidUpdate(code: code) }
    }

    /// `Y.encodeStateAsUpdate(doc, stateVector)`.
    public func encodeStateAsUpdate(since stateVector: Data? = nil) throws -> Data {
        try read { txn in
            var len: UInt32 = 0
            let out: UnsafeMutablePointer<CChar>?
            if let stateVector {
                out = stateVector.withUnsafeBytes { raw in
                    ytransaction_state_diff_v1(txn.raw, raw.baseAddress?.assumingMemoryBound(to: CChar.self),
                                               UInt32(stateVector.count), &len)
                }
            } else {
                out = ytransaction_state_diff_v1(txn.raw, nil, 0, &len)
            }
            return Self.takeBinary(out, len)
        }
    }

    /// `Y.encodeStateVector(doc)`.
    public func stateVector() throws -> Data {
        try read { txn in
            var len: UInt32 = 0
            return Self.takeBinary(ytransaction_state_vector_v1(txn.raw, &len), len)
        }
    }

    /// Runs `body` (which commits its own transaction, e.g. an undo) and returns the update it produced.
    func capturingUpdate(_ body: () -> Bool) -> Data? {
        sink.begin()
        let changed = body()
        let update = sink.end()
        return changed ? update : nil
    }

    static func takeBinary(_ ptr: UnsafeMutablePointer<CChar>?, _ len: UInt32) -> Data {
        guard let ptr else { return Data() }
        defer { ybinary_destroy(ptr, len) }
        return Data(bytes: ptr, count: Int(len))
    }
}

/// Collects the update yrs emits when a local transaction commits.
final class UpdateSink {
    private var capturing = false
    private var captured: [Data] = []

    func begin() { capturing = true; captured.removeAll() }
    func end() -> Data? {
        capturing = false
        defer { captured.removeAll() }
        // One commit produces one update; more would only appear if a nested commit happened.
        return captured.last
    }
    func receive(_ update: Data) { if capturing { captured.append(update) } }
}

public struct ReadTransaction {
    let raw: OpaquePointer
}

public struct WriteTransaction {
    let raw: OpaquePointer
    var read: ReadTransaction { ReadTransaction(raw: raw) }
}
