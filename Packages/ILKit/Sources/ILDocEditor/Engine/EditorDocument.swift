import Foundation
import ILDocModel
import OSLog

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor")

/// Something showing part of the document (the main text view, a table cell editor).
@MainActor
protocol EditorDocumentObserver: AnyObject {
    /// True while an input method has marked text: remote changes wait until it commits.
    var isComposing: Bool { get }
    /// Cell editors find their path through the main editor, so they refresh after it.
    var isCellEditor: Bool { get }
    /// Before a change this observer didn't make: remember the selection as relative positions.
    func documentWillChange(scope: [Int]?)
    /// After a change. `scope` is the path that changed (nil: anything, e.g. a remote update).
    func documentDidChange(scope: [Int]?, origin: AnyObject?)
}

/// One open collaborative document: the yrs document, local undo, and fan-out to every view of
/// it. Lives on the main actor next to TextKit (`YrsDocument` is not `Sendable`; its operations
/// take milliseconds). Every local change produces one v1 update for `onLocalUpdate`.
@MainActor
public final class EditorDocument {
    public static let localOrigin = "il.local"

    public let yrs: YrsDocument
    public let undoManager: YrsUndoManager
    /// Set when the server's `schema_version` isn't the one this build implements (spec 7.3 step 5).
    public var isReadOnly = false
    /// Every local update (typing, commands, undo/redo), in order. The sync service batches them.
    public var onLocalUpdate: ((Data) -> Void)?
    /// Called after any change (local or remote), e.g. to refresh the Markdown preview.
    public var onChange: (() -> Void)?

    private struct WeakObserver { weak var value: EditorDocumentObserver? }
    private var observers: [WeakObserver] = []
    private var queuedRemote: [() throws -> Void] = []
    /// While views refresh after a remote change or undo: the top-level blocks it touched (nil:
    /// the root's children themselves changed, so re-read everything). Views re-read only these.
    private(set) var lastChangedTopLevel: Set<Int>?

    public init(yrs: YrsDocument) {
        yrs.localOrigin = Self.localOrigin
        self.yrs = yrs
        self.undoManager = YrsUndoManager(document: yrs)
    }

    func addObserver(_ observer: EditorDocumentObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
        observers.append(WeakObserver(value: observer))
    }

    func removeObserver(_ observer: EditorDocumentObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    private var liveObservers: [EditorDocumentObserver] {
        let live = observers.compactMap(\.value)
        return live.filter { !$0.isCellEditor } + live.filter(\.isCellEditor)
    }

    public var isComposing: Bool { liveObservers.contains { $0.isComposing } }

    // MARK: Local changes

    /// Records a local update (already applied to `yrs`) and sends it on.
    func commit(_ update: Data?) {
        guard let update else { return }
        onLocalUpdate?(update)
        onChange?()
    }

    /// Writes the result of a tree command: the children of `scope` change from `old` to `new`.
    /// Only the differing range is rewritten, and inside it only the differences.
    func write(scope: [Int], old: PMNode, new: PMNode) throws {
        let a = old.children, b = new.children
        var prefix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(a.count, b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let update = try yrs.replaceChildren(of: scope, range: prefix..<(a.count - suffix),
                                             with: Array(b[prefix..<(b.count - suffix)]))
        commit(update)
    }

    /// Notifies the other views (the caller has already updated itself).
    func didChangeLocally(scope: [Int], origin: AnyObject) {
        for observer in liveObservers where observer !== origin {
            observer.documentWillChange(scope: scope)
        }
        for observer in liveObservers where observer !== origin {
            observer.documentDidChange(scope: scope, origin: origin)
        }
    }

    // MARK: Undo

    public var canUndo: Bool { undoManager.canUndo }
    public var canRedo: Bool { undoManager.canRedo }

    /// Ends the current undo group (structural commands are their own step, as on the website).
    func breakUndoGroup() { undoManager.stopCapturing() }

    public func undo() { runAll { undoManager.undo() } }
    public func redo() { runAll { undoManager.redo() } }

    private func runAll(_ body: () -> Data?) {
        let views = liveObservers
        views.forEach { $0.documentWillChange(scope: nil) }
        var update: Data?
        lastChangedTopLevel = yrs.trackingTopLevelChanges { update = body() }
        views.forEach { $0.documentDidChange(scope: nil, origin: nil) }
        lastChangedTopLevel = nil
        commit(update)
    }

    // MARK: Remote changes

    /// Applies a change that didn't come from this editor (a collaborator's update, a reloaded
    /// `/state`). Every view keeps its selection through relative positions. While an input method
    /// is composing, the change waits so the marked range is never rewritten under it.
    public func performRemoteChange(_ change: @escaping () throws -> Void) throws {
        if isComposing {
            queuedRemote.append(change)
            return
        }
        let views = liveObservers
        views.forEach { $0.documentWillChange(scope: nil) }
        defer {
            views.forEach { $0.documentDidChange(scope: nil, origin: nil) }
            lastChangedTopLevel = nil
            onChange?()
        }
        lastChangedTopLevel = nil
        lastChangedTopLevel = try yrs.trackingTopLevelChanges { try change() }
    }

    /// Runs remote changes that waited for a composition to end.
    func compositionDidEnd() {
        guard !isComposing, !queuedRemote.isEmpty else { return }
        let queued = queuedRemote
        queuedRemote = []
        for change in queued {
            do { try performRemoteChange(change) } catch {
                logger.error("Queued remote change failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public var pendingRemoteChanges: Int { queuedRemote.count }
}
