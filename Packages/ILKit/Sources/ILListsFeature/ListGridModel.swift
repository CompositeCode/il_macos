import AppKit
import ILCore
import ILGrid
import Observation
import OSLog
import UniformTypeIdentifiers

private let logger = Logger(subsystem: "app.interlinedlist.mac", category: "ListGrid")

/// One edit conflict shown in the **Resolve edit conflict** sheet, from the grid or from a form/board.
struct RowEditConflict: Identifiable, Equatable {
    var id: String { "\(rowID):\(current.version)" }
    var rowID: String
    var conflicts: [RowConflictItem]
    var current: RowItem
    /// What the person tried to change.
    var attempted: [String: JSONValue]
    /// Set when the conflict came from the grid (resolved through `GridEditController`).
    var grid: GridEditConflict?

    init(grid: GridEditConflict) {
        rowID = grid.rowID
        conflicts = grid.conflicts.map { RowConflictItem(key: $0.key, base: $0.base, mine: $0.mine, theirs: $0.theirs) }
        current = RowItem(grid.current)
        attempted = grid.attempted
        self.grid = grid
    }

    init(rowID: String, conflicts: [RowConflictItem], current: RowItem, attempted: [String: JSONValue]) {
        self.rowID = rowID
        self.conflicts = conflicts
        self.current = current
        self.attempted = attempted
        grid = nil
    }
}

/// The table view's state: the live rows client, the paged cache, edits, deletes with undo and live updates
/// (SPECIFICATION.md 8.5). SwiftUI owns this; AppKit owns scrolling and the keyboard (`DataGridView`).
@MainActor
@Observable
final class ListGridModel {
    let listID: String
    @ObservationIgnored let api: any ListRowsAPI
    @ObservationIgnored let client: ListRowsClient
    let cache: PagedRowCache
    let editor: GridEditController

    private(set) var fields: [FieldItem] = []
    private(set) var gridFields: [GridField] = []
    var conflict: RowEditConflict?
    var message: String?
    private(set) var selection = IndexSet()
    var isEditable = true
    /// The field the table is grouped by; header clicks on other columns can't change the sort then.
    var groupKey: String?

    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored weak var controller: GridTableController?
    /// Called with the row index and field key when the cell cursor moves (presence).
    @ObservationIgnored var onFocus: ((RowItem?, String?) -> Void)?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Rows this window just created or deleted, so their own realtime echo doesn't reload the grid.
    @ObservationIgnored private var localWrites: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored var refreshDelay: Duration = .milliseconds(250)

    init(listID: String, api: any ListRowsAPI, query: GridQuery = GridQuery(), configuration: PagedRowCache.Configuration = .init()) {
        self.listID = listID
        self.api = api
        client = ListRowsClient(listID: listID, api: api)
        cache = PagedRowCache(fetcher: client, query: query, configuration: configuration)
        editor = GridEditController(cache: cache, writer: client)
        editor.onConflict = { [weak self] conflict in self?.conflict = RowEditConflict(grid: conflict) }
        editor.onError = { [weak self] message in self?.message = message }
    }

    func start() { cache.start() }

    func setQuery(_ query: GridQuery) {
        cache.setQuery(query)
        selection = []
    }

    /// Columns: visible fields in schema order (or the view's column order), minus hidden ones.
    func setFields(_ fields: [FieldItem], hidden: Set<String>, order: [String] = [], widths: [String: Double] = [:]) {
        self.fields = fields
        var visible = fields.filter { !$0.isArchived && !hidden.contains($0.key) }
        if !order.isEmpty {
            visible.sort { (order.firstIndex(of: $0.key) ?? Int.max, $0.displayOrder) < (order.firstIndex(of: $1.key) ?? Int.max, $1.displayOrder) }
        }
        let columns = visible.map { GridField($0, width: widths[$0.key]) }
        if columns != gridFields { gridFields = columns }
    }

    var sort: GridSort? { cache.query.sort }

    var actions: DataGridActions {
        DataGridActions(
            commit: { [weak self] row, key, value in Task { await self?.commit(rowIndex: row, key: key, value: value) } },
            move: { [weak self] rows, direction in Task { await self?.move(rows, direction) } },
            paste: { [weak self] plan in Task { await self?.paste(plan) } },
            sortChanged: { [weak self] sort in
                guard let self else { return }
                if let groupKey, sort?.key != groupKey {
                    // One server sort key: a grouped table stays sorted by its group field (either direction).
                    let flipped = GridSort(key: groupKey, direction: cache.query.sort?.direction == .ascending ? .descending : .ascending)
                    if sort != nil {
                        message = "Grouped rows are sorted by the group field. Ungroup to sort by another column."
                        controller?.setSort(cache.query.sort)
                        return
                    }
                    var query = cache.query
                    query.sort = flipped
                    setQuery(query)
                    controller?.setSort(flipped)
                    onSortChange?(flipped)
                    return
                }
                var query = cache.query
                query.sort = sort
                setQuery(query)
                onSortChange?(sort)
            },
            selectionChanged: { [weak self] rows in self?.selection = rows },
            deleteRows: { [weak self] rows in Task { await self?.delete(rowIndexes: rows) } },
            focusChanged: { [weak self] row, key in
                guard let self else { return }
                onFocus?(row.flatMap { self.cache.row(at: $0) }.map(RowItem.init), key)
            },
            dragItem: { [weak self] index in self?.dragItem(forRowAt: index) }
        )
    }

    /// A row on the drag pasteboard (Send to… by dragging rows onto a list or document, SPECIFICATION.md 12).
    func dragItem(forRowAt index: Int) -> NSPasteboardItem? {
        guard let row = cache.row(at: index), let data = try? SendDragItem.row(row.id, listID: listID).pasteboardData() else { return nil }
        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType(UTType.interlinedListSendItem.identifier))
        return item
    }

    /// Header clicks change the sort; the window saves it to the view.
    @ObservationIgnored var onSortChange: ((GridSort?) -> Void)?

    var selectedRows: [RowItem] { selection.compactMap { cache.row(at: $0) }.map(RowItem.init) }

    // MARK: Edits

    @discardableResult
    func commit(rowIndex: Int, key: String, value: JSONValue) async -> GridEditOutcome {
        guard let row = cache.row(at: rowIndex) else { return .notLoaded }
        var data = row.data
        data[key] = JSONValue.present(value)
        if let problem = RowValidator.validate(data, fields: fields, changedKeys: [key])[key] {
            message = "\(fields.first { $0.key == key }?.label ?? key): \(problem)"
            NSSound.beep()
            return .failed(problem)
        }
        let previous = row.data[key] ?? .null
        let outcome = await editor.commit(rowIndex: rowIndex, key: key, value: value)
        if case .saved = outcome {
            registerUndo("Edit", undo: { model in
                await model.editor.commit(rowID: row.id, changes: [key: previous])
            }, redo: { model in
                await model.editor.commit(rowID: row.id, changes: [key: value])
            })
        }
        return outcome
    }

    func move(_ rows: [Int], _ direction: GridMoveDirection) async {
        // Move the edge first so the selection keeps its shape.
        let ordered = direction == .up ? rows.sorted() : rows.sorted(by: >)
        for row in ordered where !(await editor.move(rowIndex: row, direction)) { break }
    }

    /// Paste: local all-or-nothing validation (types by the planner, schema rules here), then PATCH per
    /// existing row and `rows:batch` for new rows; a single Undo restores the old values and deletes new rows.
    func paste(_ plan: GridPastePlan) async {
        guard plan.isValid else {
            message = plan.errors.map(\.message).joined(separator: "\n")
            NSSound.beep()
            return
        }
        var problems: [String] = []
        var previous: [(rowID: String, values: [String: JSONValue])] = []
        for update in plan.updates {
            guard let index = cache.index(ofRowID: update.rowID), let row = cache.row(at: index) else { continue }
            var data = row.data
            for (key, value) in update.changes { data[key] = JSONValue.present(value) }
            for (key, problem) in RowValidator.validate(data, fields: fields, changedKeys: Set(update.changes.keys)) {
                problems.append("Row \(index + 1), \(fields.first { $0.key == key }?.label ?? key): \(problem)")
            }
            previous.append((row.id, update.changes.keys.reduce(into: [:]) { $0[$1] = row.data[$1] ?? .null }))
        }
        for (offset, data) in plan.newRowBatches.flatMap({ $0 }).enumerated() {
            for (key, problem) in RowValidator.validate(data, fields: fields) {
                problems.append("New row \(offset + 1), \(fields.first { $0.key == key }?.label ?? key): \(problem)")
            }
        }
        guard problems.isEmpty else {
            message = "Nothing was pasted.\n" + problems.prefix(8).joined(separator: "\n")
            NSSound.beep()
            return
        }
        let created = await createAndApply(plan)
        let result = created.result
        if !result.conflicts.isEmpty, let first = result.conflicts.first { conflict = RowEditConflict(grid: first) }
        if !result.failures.isEmpty { message = result.failures.prefix(5).joined(separator: "\n") }
        let newIDs = created.ids
        let pasted = plan.updates.map { (rowID: $0.rowID, values: $0.changes) }
        registerUndo("Paste", undo: { model in
            for item in previous { await model.editor.commit(rowID: item.rowID, changes: item.values) }
            if !newIDs.isEmpty { await model.performDelete(newIDs) }
        }, redo: { model in
            for item in pasted { await model.editor.commit(rowID: item.rowID, changes: item.values) }
            if !newIDs.isEmpty { await model.performRestore(newIDs) }
        })
    }

    /// Runs the plan, tracking the IDs of rows it creates (for Undo and to skip their realtime echo).
    private func createAndApply(_ plan: GridPastePlan) async -> (result: GridEditController.PasteResult, ids: [String]) {
        let recorder = CreatedRowRecorder(inner: client)
        let applier = GridEditController(cache: cache, writer: recorder)
        applier.onConflict = editor.onConflict
        let result = await applier.apply(plan)
        let ids = recorder.ids
        noteLocal(ids)
        return (result, ids)
    }

    // MARK: Delete and restore

    /// Deletes the rows at these indexes (≤ 500 per request, all or nothing) and registers Undo (restore).
    @discardableResult
    func delete(rowIndexes: [Int]) async -> [String] {
        let rows = rowIndexes.compactMap { cache.row(at: $0) }
        guard rows.count == rowIndexes.count, !rows.isEmpty else {
            message = "Some of those rows haven't loaded yet."
            return []
        }
        let ids = rows.map(\.id)
        do {
            var deleted: [String] = []
            for start in stride(from: 0, to: ids.count, by: 500) {
                deleted += try await api.deleteRows(listID, ids: Array(ids[start..<min(start + 500, ids.count)]))
            }
            noteLocal(deleted)
            controller?.tableView.deselectAll(nil)
            reload()
            registerUndo(deleted.count == 1 ? "Delete Row" : "Delete Rows",
                         undo: { model in await model.performRestore(deleted) },
                         redo: { model in await model.performDelete(deleted) })
            return deleted
        } catch {
            message = ILError.from(error).message
            return []
        }
    }

    /// Restores deleted rows (Undo of a delete). Doesn't register Undo itself.
    func performRestore(_ ids: [String]) async {
        do {
            for id in ids { _ = try await api.restoreRow(listID, rowID: id) }
            noteLocal(ids)
            reload()
        } catch {
            message = ILError.from(error).message
        }
    }

    /// Deletes rows by ID (Redo of a delete, Undo of a paste). Doesn't register Undo itself.
    func performDelete(_ ids: [String]) async {
        do {
            for start in stride(from: 0, to: ids.count, by: 500) {
                _ = try await api.deleteRows(listID, ids: Array(ids[start..<min(start + 500, ids.count)]))
            }
            noteLocal(ids)
            reload()
        } catch {
            message = ILError.from(error).message
        }
    }

    /// Reloads every page (rows were added, deleted or moved), keeping the scroll position.
    func reload() {
        client.forgetCursors()
        cache.invalidate(keepCount: true)
    }

    func noteLocal(_ ids: [String]) {
        let now = ContinuousClock.now
        for id in ids { localWrites[id] = now }
        localWrites = localWrites.filter { now - $0.value < .seconds(10) }
    }

    // MARK: Live updates (`row.*` on `list/<id>`)

    /// Applies one realtime event: newer row versions are refetched in place; creates, deletes and
    /// position moves reload the pages (debounced), unless they echo this window's own writes.
    func handle(_ event: RealtimeEvent) {
        guard event.channel == "list/\(listID)" || event.data?["list_id"]?.stringValue == listID else { return }
        let data = event.data ?? [:]
        let ids = data["row_ids"]?.arrayValue?.compactMap(\.stringValue) ?? data["row_id"]?.stringValue.map { [$0] } ?? []
        switch event.type {
        case "row.updated":
            let version = data["version"]?.intValue ?? Int.max
            for id in ids { refetchIfNewer(id, version: version) }
        case "row.moved":
            if (sort?.key ?? "position") == "position", !ids.allSatisfy({ localWrites[$0] != nil }) {
                scheduleReload()
            } else {
                for id in ids { refetchIfNewer(id, version: data["version"]?.intValue ?? Int.max) }
            }
        case "row.created", "row.deleted":
            let now = ContinuousClock.now
            let ownEcho = !ids.isEmpty && ids.allSatisfy { localWrites[$0].map { now - $0 < .seconds(10) } ?? false }
            if !ownEcho { scheduleReload() }
        case "list.synced":
            scheduleReload()
        default:
            break
        }
    }

    private func refetchIfNewer(_ id: String, version: Int) {
        guard cache.index(ofRowID: id) != nil else { return }
        if let known = client.knownVersion(of: id), known >= version { return }
        Task {
            do {
                let row = try await api.row(listID, rowID: id)
                client.noteVersion(row.version, of: row.id)
                cache.replace(GridRow(row))
            } catch {
                logger.error("Refetching \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func scheduleReload() {
        refreshTask?.cancel()
        let delay = refreshDelay
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    // MARK: Conflicts

    /// Applies the person's choices from the **Resolve edit conflict** sheet.
    func resolve(_ conflict: RowEditConflict, choices: [String: GridConflictChoice]) async {
        self.conflict = nil
        if let grid = conflict.grid {
            _ = await editor.resolve(grid, choices: choices)
        } else if let index = cache.index(ofRowID: conflict.rowID), let row = cache.row(at: index) {
            _ = await editor.resolve(GridEditConflict(rowID: conflict.rowID, conflicts: conflict.conflicts.map {
                GridConflict(key: $0.key, base: $0.base, mine: $0.mine, theirs: $0.theirs)
            }, current: row, attempted: conflict.attempted), choices: choices)
        }
    }

    // MARK: Undo

    typealias UndoWork = @MainActor (ListGridModel) async -> Void

    /// Registers both directions at once: the server work is async, but Undo/Redo registration must happen
    /// synchronously inside the undo handler (so the inverse lands on the redo stack, in the right group).
    private func registerUndo(_ name: String, undo: @escaping UndoWork, redo: @escaping UndoWork) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.registerUndo(name, undo: redo, redo: undo)
                Task { await undo(model) }
            }
        }
        undoManager.setActionName(name)
    }
}

/// Wraps a writer to note which rows a paste created.
private final class CreatedRowRecorder: GridRowWriting, @unchecked Sendable {
    let inner: any GridRowWriting
    private let lock = NSLock()
    private var created: [String] = []

    init(inner: any GridRowWriting) { self.inner = inner }

    var ids: [String] { lock.withLock { created } }

    func patchRow(id: String, changes: [String: JSONValue], expect: [String: JSONValue], ifMatchVersion: Int) async throws -> GridRow {
        try await inner.patchRow(id: id, changes: changes, expect: expect, ifMatchVersion: ifMatchVersion)
    }

    func createRows(_ rows: [[String: JSONValue]]) async throws -> [GridRow] {
        let made = try await inner.createRows(rows)
        lock.withLock { created += made.map(\.id) }
        return made
    }

    func moveRow(id: String, to placement: GridRowPlacement) async throws -> GridRow {
        try await inner.moveRow(id: id, to: placement)
    }
}
