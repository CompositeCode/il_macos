import CYrs
import Foundation

/// Collects which top-level children of the root fragment a transaction touched, from
/// `observe_deep` event paths (S-1 / D-22 gate section 5: scope remote refreshes instead of
/// re-reading the whole tree). Only collects while a `trackingTopLevelChanges` call runs.
final class TopLevelChanges {
    var active = false
    var indexes = Set<Int>()
    /// The fragment's own children changed (inserted, deleted or moved): indexes shifted.
    var structural = false

    func reset() {
        indexes.removeAll()
        structural = false
    }

    func record(_ event: YEvent) {
        var event = event
        var len: UInt32 = 0
        let path: UnsafeMutablePointer<YPathSegment>?
        switch Int32(event.tag) {
        case Y_XML_ELEM: path = withUnsafePointer(to: &event.content.xml_elem) { yxmlelem_event_path($0, &len) }
        case Y_XML_TEXT: path = withUnsafePointer(to: &event.content.xml_text) { yxmltext_event_path($0, &len) }
        default:
            structural = true
            return
        }
        defer { if let path { ypath_destroy(path, len) } }
        guard let path, len > 0, path[0].tag == CChar(Y_EVENT_PATH_INDEX) else {
            // An event on the fragment itself.
            structural = true
            return
        }
        indexes.insert(Int(path[0].value.index))
    }
}

extension YrsDocument {
    func observeTopLevelChanges() {
        let state = Unmanaged.passUnretained(changes).toOpaque()
        "il.toplevel".withCString { key in
            yobserve_deep(fragment, UInt32(strlen(key)), key, state) { state, count, events in
                guard let state, let events else { return }
                let changes = Unmanaged<TopLevelChanges>.fromOpaque(state).takeUnretainedValue()
                guard changes.active, !changes.structural else { return }
                for i in 0..<Int(count) { changes.record(events[i]) }
            }
        }
    }

    /// Runs `body` (applying an update, undo) and returns the indexes of the top-level blocks it
    /// changed, or nil when the root's own children changed (so indexes may have shifted).
    public func trackingTopLevelChanges(_ body: () throws -> Void) rethrows -> Set<Int>? {
        changes.reset()
        changes.active = true
        defer { changes.active = false }
        try body()
        return changes.structural ? nil : changes.indexes
    }
}
