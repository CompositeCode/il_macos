import AppKit
import ILCore
import SwiftUI

/// SwiftUI wrapper for the AppKit grid. SwiftUI owns state (fields, sort, editability); AppKit owns
/// scrolling, cell reuse, selection and keyboard handling.
public struct DataGridView: NSViewRepresentable {
    let dataSource: any GridDataSource
    let fields: [GridField]
    let sort: GridSort?
    let grouping: GridGrouping?
    let isEditable: Bool
    let actions: DataGridActions
    let onReady: (@MainActor (GridTableController) -> Void)?

    public init(dataSource: any GridDataSource, fields: [GridField], sort: GridSort? = nil, grouping: GridGrouping? = nil,
                isEditable: Bool = true, actions: DataGridActions = DataGridActions(),
                onReady: (@MainActor (GridTableController) -> Void)? = nil) {
        self.dataSource = dataSource
        self.fields = fields
        self.sort = sort
        self.grouping = grouping
        self.isEditable = isEditable
        self.actions = actions
        self.onReady = onReady
    }

    public func makeCoordinator() -> GridTableController {
        GridTableController(dataSource: dataSource, fields: fields)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator
        controller.actions = actions
        controller.isEditable = isEditable
        controller.setSort(sort)
        controller.setGrouping(grouping)
        onReady?(controller)
        return controller.scrollView
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        let controller = context.coordinator
        controller.actions = actions
        controller.isEditable = isEditable
        controller.setDataSource(dataSource)
        controller.setFields(fields)
        controller.setSort(sort)
        controller.setGrouping(grouping)
    }
}
