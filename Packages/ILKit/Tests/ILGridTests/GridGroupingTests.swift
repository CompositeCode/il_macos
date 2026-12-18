import AppKit
import Foundation
import ILCore
import Testing
@testable import ILGrid

/// Group headers in a grouped table: derived from loaded rows, one per group even across pages and gaps,
/// collapsible, and invisible to selection, keyboard navigation and the owner's row indexes.
@MainActor
struct GridGroupingTests {
    /// Rows already sorted by `g`, served by offset.
    struct GroupedRows: GridRowFetching {
        let count: Int
        let group: @Sendable (Int) -> String
        func fetchRows(query: GridQuery, offset: Int, limit: Int) async throws -> GridPage {
            let end = min(offset + limit, count)
            let rows = (offset..<end).map { GridRow(id: "r_\($0)", version: 1, position: "\($0)", data: ["g": .string(group($0))]) }
            return GridPage(rows: rows, offset: offset, total: count, hasMore: end < count)
        }
    }

    // MARK: Layout (pure)

    @Test func headersGoWhereTheValueChanges() {
        let layout = GridGroupLayout(keys: ["a", "a", "b", "b", "b", "c"], isCountExact: true)
        #expect(layout.count == 9)
        #expect(layout.headers.map(\.key) == ["a", "b", "c"])
        #expect(layout.headers.map(\.count) == [2, 3, 1])
        #expect(layout.headers.allSatisfy { $0.isCountExact })
        #expect(layout.item(at: 0) == .header(layout.headers[0]))
        #expect(layout.item(at: 1) == .row(0))
        #expect(layout.item(at: 3) == .header(layout.headers[1]))
        #expect(layout.dataIndex(atDisplay: 4) == 2)
        #expect(layout.displayIndex(ofData: 5) == 8)
        #expect(layout.displayIndex(ofHeader: "c") == 7)
    }

    @Test func aGroupSpanningAnUnloadedGapGetsOneHeader() {
        // Rows 0–2 and 6–8 loaded (pages either side of an evicted or unloaded one), all in group "a".
        let keys: [String?] = ["a", "a", "a", nil, nil, nil, "a", "a", "b"]
        let layout = GridGroupLayout(keys: keys, isCountExact: true)
        #expect(layout.headers.map(\.key) == ["a", "b"])
        #expect(layout.headers[0].count == 8, "the gap is between two rows of the group, so it's in the group")
        #expect(layout.headers[0].isCountExact)
        #expect(layout.count == keys.count + 2)
    }

    @Test func anUnknownEdgeMakesTheCountALowerBound() {
        // Group "a" ends somewhere in the unloaded gap; "b" starts at its first known row.
        let layout = GridGroupLayout(keys: ["a", "a", nil, nil, "b", "b"], isCountExact: false)
        #expect(layout.headers.map(\.countText) == ["2+", "2+"])
        // Placeholders stay where they are (before b's header) until they load.
        #expect(layout.item(at: 3) == .row(2))
        #expect(layout.item(at: 5) == .header(layout.headers[1]))
        // The last group is exact only when the total is.
        let exact = GridGroupLayout(keys: ["a", "b", "b"], isCountExact: true)
        #expect(exact.headers.last?.countText == "2")
    }

    @Test func collapsingHidesKnownRowsOnly() {
        let layout = GridGroupLayout(keys: ["a", "a", "a", nil, "b"], isCountExact: true, collapsed: ["a"])
        // header a, placeholder row 3 (might still be in "a"), header b, row 4.
        #expect(layout.count == 4)
        #expect(layout.headers[0].isCollapsed)
        #expect(layout.item(at: 1) == .row(3))
        #expect(layout.displayIndex(ofData: 1) == nil)
        #expect(layout.displayIndex(ofData: 4) == 3)
        // Paging still sees the collapsed group's first row through its header.
        #expect(layout.dataRange(forDisplay: 0..<4) == 0..<5)
    }

    @Test func emptyValuesFormTheirOwnGroup() {
        let row = { (value: JSONValue?) in GridRow(id: "r", version: 1, position: "a", data: value.map { ["s": $0] } ?? [:]) }
        let grouping = GridGrouping(field: GridField(key: "s", label: "Status", type: .select))
        #expect(grouping.key(of: row(nil)) == "")
        #expect(grouping.key(of: row(.null)) == "")
        #expect(grouping.key(of: row(.string(""))) == "")
        #expect(grouping.key(of: row(.array([]))) == "")
        #expect(grouping.key(of: row(.string("open"))) != grouping.key(of: row(.number(1))))
    }

    @Test func tailGrowthIsDetected() {
        let old = GridGroupLayout(keys: ["a", "a", nil], isCountExact: false)
        let grown = GridGroupLayout(keys: ["a", "a", nil, nil, nil], isCountExact: false)
        let newHeader = GridGroupLayout(keys: ["a", "a", "b", nil, nil], isCountExact: false)
        #expect(grown.extendsTail(of: old))
        #expect(!newHeader.extendsTail(of: old))
    }

    // MARK: Paged cache

    @Test func aGroupSpanningPagesKeepsOneHeaderAfterEviction() async throws {
        // 400 rows in groups of 150: groups cross page boundaries (page size 100).
        let server = GroupedRows(count: 400) { "group \($0 / 150)" }
        var configuration = PagedRowCache.Configuration()
        configuration.requestDelay = .zero
        configuration.maxCachedPages = 2
        configuration.prefetchAhead = 0
        configuration.prefetchBehind = 0
        configuration.reportedTotalCap = nil
        let cache = PagedRowCache(fetcher: server, query: GridQuery(sort: GridSort(key: "g")), configuration: configuration)
        let controller = GridTableController(dataSource: cache, fields: [GridField(key: "g", label: "G", type: .text)])
        controller.setGrouping(GridGrouping(field: GridField(key: "g", label: "G", type: .text)))
        cache.start()
        await cache.waitUntilIdle()
        for page in 0..<4 {
            cache.visibleRangeDidChange((page * 100)..<(page * 100 + 10))
            await cache.waitUntilIdle()
        }
        #expect(cache.cachedPageCount <= 2, "early pages were evicted")
        let layout = try #require(controller.layout)
        #expect(layout.headers.map { controller.groupLabel(for: $0.key) } == ["group 0", "group 1", "group 2"])
        #expect(layout.headers.map(\.count) == [150, 150, 100])
        #expect(layout.headers.allSatisfy { $0.isCountExact })
        #expect(controller.tableView.numberOfRows == 403)
    }

    // MARK: Table behaviour

    final class Recorder {
        var selections: [IndexSet] = []
        var commits: [(Int, String)] = []
        var deletes: [[Int]] = []
    }

    func makeGroupedGrid() -> (GridTableController, NSWindow, Recorder) {
        let source = StaticRows(count: 6)
        for index in 0..<6 { source.rows[index].data["status"] = .string(index < 2 ? "open" : "done") }
        let fields = [GridField(key: "title", label: "Title", type: .text), GridField(key: "done", label: "Done", type: .boolean)]
        let controller = GridTableController(dataSource: source, fields: fields)
        let recorder = Recorder()
        controller.actions = DataGridActions(commit: { row, key, _ in recorder.commits.append((row, key)) },
                                             selectionChanged: { recorder.selections.append($0) },
                                             deleteRows: { recorder.deletes.append($0) })
        controller.setGrouping(GridGrouping(field: GridField(key: "status", label: "Status", type: .text)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        controller.scrollView.frame = window.contentLayoutRect
        controller.scrollView.layoutSubtreeIfNeeded()
        window.makeFirstResponder(controller.tableView)
        return (controller, window, recorder)
    }

    func key(_ window: NSWindow, _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    @Test func headersAreGroupRowsWithValueAndCount() throws {
        let (grid, window, _) = makeGroupedGrid()
        defer { window.close() }
        let table = grid.tableView
        #expect(table.numberOfRows == 8)
        #expect(grid.tableView(table, isGroupRow: 0))
        #expect(grid.tableView(table, isGroupRow: 3))
        #expect(!grid.tableView(table, isGroupRow: 1))
        let header = try #require(grid.tableView(table, viewFor: nil, row: 3) as? GridGroupHeaderView)
        #expect(header.label == "done")
        #expect(header.header?.countText == "4")
    }

    @Test func selectionAndArrowKeysSkipHeaders() {
        let (grid, window, recorder) = makeGroupedGrid()
        defer { window.close() }
        let table = grid.tableView
        // Clicking or selecting a header does nothing.
        #expect(grid.tableView(table, selectionIndexesForProposedSelection: IndexSet([0, 1, 3])) == IndexSet([1]))
        grid.select(row: 1)                                        // data row 1 = table row 2
        #expect(table.selectedRow == 2)
        table.keyDown(with: key(window, 125, "\u{F701}"))          // ↓ over the "done" header
        #expect(table.selectedRow == 4)
        #expect(recorder.selections.last == IndexSet([2]), "the owner sees data indexes")
        table.keyDown(with: key(window, 126, "\u{F700}"))          // ↑ back over it
        #expect(table.selectedRow == 2)
        table.keyDown(with: key(window, 126, "\u{F700}"))
        #expect(table.selectedRow == 1)
        table.keyDown(with: key(window, 126, "\u{F700}"))          // nothing above but a header: stays
        #expect(table.selectedRow == 1)
        table.keyDown(with: key(window, 125, "\u{F701}", .shift))  // ⇧↓ extends
        #expect(table.selectedRowIndexes == IndexSet([1, 2]))
        table.keyDown(with: key(window, 51, "\u{7F}", .command))   // ⌘⌫ deletes data rows 0 and 1
        #expect(recorder.deletes == [[0, 1]])
    }

    @Test func collapsingAGroupHidesItsRowsAndKeepsTheSelection() {
        let (grid, window, recorder) = makeGroupedGrid()
        defer { window.close() }
        grid.select(row: 4)                                        // a "done" row
        grid.toggleGroup(grid.layout?.headers.first?.key ?? "")    // collapse "open"
        #expect(grid.tableView.numberOfRows == 6)
        #expect(grid.tableView.selectedRow == 4, "data row 4 moved up two table rows")
        #expect(recorder.selections.last == IndexSet([4]))
        // Selecting a row in a collapsed group expands it.
        grid.select(row: 0)
        #expect(grid.tableView.numberOfRows == 8)
        #expect(grid.tableView.selectedRow == 1)
    }

    @Test func editsReportDataIndexes() {
        let (grid, window, recorder) = makeGroupedGrid()
        defer { window.close() }
        grid.select(row: 3, column: 1)
        grid.tableView.keyDown(with: key(window, 49, " "))         // Space toggles the checkbox
        #expect(recorder.commits.count == 1)
        #expect(recorder.commits.first?.0 == 3)
    }

    @Test func rowsDragOutByDataIndexAndHeadersDont() {
        let (grid, window, _) = makeGroupedGrid()
        defer { window.close() }
        var asked: [Int] = []
        grid.actions.dragItem = { index in
            asked.append(index)
            let item = NSPasteboardItem()
            item.setString("row \(index)", forType: .string)
            return item
        }
        #expect(grid.tableView(grid.tableView, pasteboardWriterForRow: 0) == nil, "a header isn't a row")
        #expect(grid.tableView(grid.tableView, pasteboardWriterForRow: 4) != nil)
        #expect(asked == [2])
        grid.actions.dragItem = nil
        #expect(grid.tableView(grid.tableView, pasteboardWriterForRow: 4) == nil, "no drag without an owner hook")
    }

    @Test func customEditorsGetTheCellAndCommitByDataIndex() {
        let (grid, window, recorder) = makeGroupedGrid()
        defer { window.close() }
        var requests: [GridCustomEditRequest] = []
        grid.customEditor = { request in
            guard request.field.key == "title" else { return false }
            requests.append(request)
            return true
        }
        grid.select(row: 2, column: 0)
        grid.tableView.keyDown(with: key(window, 36, "\r"))       // Return
        #expect(requests.count == 1)
        #expect(requests.first?.rowIndex == 2)
        requests.first?.commit(.string("x"))
        #expect(recorder.commits.last?.0 == 2)
    }
}
