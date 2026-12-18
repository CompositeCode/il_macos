import AppKit
import ILCore
import ILGrid
import Observation
import SwiftUI

/// The grid's editor for person and link-to-row cells (through `GridTableController.customEditor`): the
/// picker in a popover on the cell. A single choice commits and closes; with `validation.multiple` the value
/// is committed when the popover closes.
@MainActor
enum GridReferenceEditor {
    @Observable
    final class ValueBox {
        var value: JSONValue?
        init(_ value: JSONValue?) { self.value = value }
    }

    /// Keeps each open popover's delegate alive until it closes.
    private static var open: [ObjectIdentifier: CloseHandler] = [:]

    final class CloseHandler: NSObject, NSPopoverDelegate {
        let onClose: () -> Void
        init(onClose: @escaping () -> Void) { self.onClose = onClose }
        func popoverDidClose(_ notification: Notification) { onClose() }
    }

    /// Whether this editor handles the field (link-to-row needs a target list).
    static func handles(_ field: GridField) -> Bool {
        field.type == .user || (field.type == .listRef && field.referenceListID != nil)
    }

    static func present(_ request: GridCustomEditRequest, resolver: ReferenceResolver) -> Bool {
        guard handles(request.field) else { return false }
        let popover = NSPopover()
        popover.behavior = .transient
        let box = ValueBox(request.value)
        let binding = Binding(get: { box.value }, set: { box.value = $0 })
        let close: () -> Void = { [weak popover] in popover?.performClose(nil) }
        let field = request.field
        let picker: AnyView = if field.type == .user {
            AnyView(PersonPicker(resolver: resolver, multiple: field.isMultiple, value: binding, onDone: close))
        } else {
            AnyView(RowPicker(resolver: resolver, listID: field.referenceListID ?? "", multiple: field.isMultiple, value: binding, onDone: close))
        }
        popover.contentViewController = NSHostingController(rootView: picker)
        let key = ObjectIdentifier(popover)
        let anchor = request.anchor
        let handler = CloseHandler {
            open[key] = nil
            if box.value != request.value { request.commit(box.value ?? .null) }
            if let table = anchor.enclosingScrollView?.documentView as? NSTableView { anchor.window?.makeFirstResponder(table) }
        }
        open[key] = handler
        popover.delegate = handler
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        return true
    }
}
