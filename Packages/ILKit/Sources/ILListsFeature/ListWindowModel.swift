import Foundation
import ILCore
import ILGrid
import Observation
import OSLog

private let logger = Logger(subsystem: "app.interlinedlist.mac", category: "ListWindow")

/// The list window's state (SPECIFICATION.md 8.3, 8.6): the list and its schema, views and the active view's
/// filter / sort / grouping / hidden fields, the table model, board rows for the other views, realtime and presence.
@MainActor
@Observable
final class ListWindowModel {
    let listID: String
    private(set) var list: ListItem?
    private(set) var views: [ViewItem] = []
    private(set) var currentViewID: String?
    private(set) var archivedFields: [FieldItem] = []
    var error: ILError?
    var notice: String?
    private(set) var lastSynced: Date?
    private(set) var isLoading = false

    // The active view's settings (saved to the view when the person may change it).
    var filter = RuleGroup()
    var sort: GridSort?
    var groupBy: String?
    var hidden: Set<String> = []
    var search = ""

    /// Table view.
    private(set) var grid: ListGridModel?
    /// Kanban, calendar, gallery and tree load every matching row (up to `boardLimit`).
    private(set) var boardRows: [RowItem] = []
    private(set) var boardTruncated = false
    static let boardLimit = 2_000
    private(set) var presence: ListPresence?
    /// Names for person and link-to-row IDs (cells, pickers, group headers), cached for the window.
    private(set) var references: ReferenceResolver?

    @ObservationIgnored private var listeners: [UUID] = []
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var boardTask: Task<Void, Never>?

    init(listID: String) { self.listID = listID }

    var currentView: ViewItem? { views.first { $0.id == currentViewID } }
    var kind: String { currentView?.kind ?? "table" }
    var fields: [FieldItem] { list?.fields.filter { !$0.isArchived } ?? [] }
    var visibleFields: [FieldItem] { fields.filter { !hidden.contains($0.key) } }

    /// Personal views belong to their owner; shared views need manager+.
    var canEditView: Bool {
        guard let view = currentView, let list else { return false }
        return view.isShared ? list.canManage : true
    }

    var query: GridQuery {
        GridQuery(filter: filter.isEmpty ? Optional<JSONValue>.none : filter.json, sort: effectiveSort, search: search.isEmpty ? nil : search)
    }

    /// The API sorts by one key, so a grouped table sorts by the group field (in the chosen direction when the
    /// sort is on that field): a group's rows are then contiguous and the grid can put one header above them.
    var effectiveSort: GridSort? {
        guard let groupBy, kind == "table" else { return sort ?? groupBy.map { GridSort(key: $0) } }
        return GridSort(key: groupBy, direction: sort?.key == groupBy ? sort?.direction ?? .ascending : .ascending)
    }

    /// The table's grouping (group headers in the grid), when grouped by a known field.
    var grouping: GridGrouping? {
        guard kind == "table", let groupBy, let field = fields.first(where: { $0.key == groupBy }) else { return nil }
        return GridGrouping(field: GridField(field))
    }

    /// A value as text, with names for person and link-to-row IDs (looked up and cached).
    func display(_ value: JSONValue?, _ field: FieldItem) -> String {
        references?.display(value, type: field.type, listID: field.validation?["list_id"]?.stringValue) ?? FieldEditing.display(value, field)
    }

    // MARK: Loading

    func load(_ session: Session) async {
        self.session = session
        if references == nil { references = ReferenceResolver(session: session) }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await session.lists.list(listID)
            self.list = list
            views = list.views.isEmpty ? try await session.lists.views(listID) : list.views
            if list.canManage { archivedFields = try await session.lists.fields(listID, includeArchived: true).filter(\.isArchived) }
            if currentViewID == nil || currentView == nil { selectView(views.first(where: \.isDefault)?.id ?? views.first?.id) }
            else { configureContent() }
            error = nil
            lastSynced = Date()
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Reloads the schema (after `schema.changed` or the Fields sheet) and refreshes the columns and rows.
    func reloadSchema() async {
        guard let session else { return }
        do {
            list = try await session.lists.list(listID)
            if list?.canManage == true { archivedFields = try await session.lists.fields(listID, includeArchived: true).filter(\.isArchived) }
            let keys = Set(fields.map(\.key))
            filter = filter.pruned(keeping: keys)
            hidden = hidden.intersection(keys)
            if let key = sort?.key, !keys.contains(key), !GridSort.systemKeys.contains(key) { sort = nil }
            configureContent(reloadRows: true)
            lastSynced = Date()
        } catch {
            self.error = ILError.from(error)
        }
    }

    func reloadViews() async {
        guard let session else { return }
        do {
            views = try await session.lists.views(listID)
            if currentView == nil { selectView(views.first(where: \.isDefault)?.id ?? views.first?.id) }
        } catch {
            self.error = ILError.from(error)
        }
    }

    // MARK: Views

    /// Switches view: takes its filter, sort, grouping and hidden fields.
    func selectView(_ id: String?) {
        currentViewID = id
        let view = currentView
        filter = RuleGroup(json: view?.filter) ?? RuleGroup()
        sort = view?.sort.flatMap(GridSort.init(parameter:))
        groupBy = view?.groupBy
        hidden = Set(view?.hiddenFields ?? fields.filter(\.hidden).map(\.key))
        configureContent(reloadRows: true)
    }

    /// Stores a setting on the active view when allowed; otherwise it stays local to this window.
    func saveViewSetting(_ key: String, _ value: JSONValue?) async {
        configureContent(reloadRows: true)
        guard canEditView, let view = currentView, let session else { return }
        do {
            let updated = try await session.lists.updateView(listID, viewID: view.id, ["config": view.config(setting: key, to: value)])
            replaceView(updated)
        } catch {
            self.error = ILError.from(error)
        }
    }

    func applyFilter(_ group: RuleGroup) async {
        filter = group
        await saveViewSetting("filter", group.isEmpty ? .null : group.json)
    }

    func applySort(_ newSort: GridSort?) async {
        sort = newSort
        await saveViewSetting("sort", newSort.map { .array([["field": .string($0.key), "direction": .string($0.direction.rawValue)]]) } ?? .array([]))
    }

    func applyGroup(_ key: String?) async {
        groupBy = key
        await saveViewSetting("group_by", key.map(JSONValue.string) ?? .null)
    }

    func applyHidden(_ keys: Set<String>) async {
        hidden = keys
        await saveViewSetting("hidden_columns", .array(keys.sorted().map(JSONValue.string)))
    }

    func replaceView(_ view: ViewItem) {
        if let index = views.firstIndex(where: { $0.id == view.id }) { views[index] = view } else { views.append(view) }
    }

    func createView(name: String, kind: String, shared: Bool) async {
        guard let session else { return }
        do {
            var config: [String: JSONValue] = [:]
            if !filter.isEmpty { config["filter"] = filter.json }
            if let sort { config["sort"] = .array([["field": .string(sort.key), "direction": .string(sort.direction.rawValue)]]) }
            if !hidden.isEmpty { config["hidden_columns"] = .array(hidden.sorted().map(JSONValue.string)) }
            let pick: (String) -> String? = { type in self.fields.first { $0.type == type }?.key }
            switch kind {
            case "kanban": if let key = groupBy ?? fields.first(where: { ["select", "priority", "user"].contains($0.type) })?.key { config["kanban_field"] = .string(key) }
            case "calendar": if let key = pick("date") ?? pick("datetime") { config["date_field"] = .string(key) }
            case "gallery": if let key = pick("image") { config["cover_field"] = .string(key) }
            case "tree": if let key = pick("list_ref") { config["parent_field"] = .string(key) }
            default: break
            }
            let view = try await session.lists.createView(listID, name: name, kind: kind, shared: shared, config: .object(config))
            views.append(view)
            selectView(view.id)
        } catch {
            self.error = ILError.from(error)
        }
    }

    func renameView(_ view: ViewItem, to name: String) async {
        await perform { replaceView(try await $0.lists.updateView(listID, viewID: view.id, ["name": .string(name)])) }
    }

    func deleteView(_ view: ViewItem) async {
        await perform {
            try await $0.lists.deleteView(listID, viewID: view.id)
            views.removeAll { $0.id == view.id }
            if currentViewID == view.id { selectView(views.first(where: \.isDefault)?.id ?? views.first?.id) }
        }
    }

    func forkView(_ view: ViewItem) async {
        await perform {
            let fork = try await $0.lists.forkView(listID, viewID: view.id)
            views.append(fork)
            selectView(fork.id)
        }
    }

    /// `PATCH …/views/{id}` can't change `scope`, so sharing a personal view creates a shared copy (same
    /// name, kind and config) and removes the personal one.
    func shareWithEveryone(_ view: ViewItem) async {
        await perform {
            let shared = try await $0.lists.createView(listID, name: view.name, kind: view.kind, shared: true, config: view.config)
            try await $0.lists.deleteView(listID, viewID: view.id)
            views.removeAll { $0.id == view.id }
            views.append(shared)
            if currentViewID == view.id { currentViewID = shared.id }
        }
    }

    func makeMyDefault(_ view: ViewItem) async {
        await perform {
            try await $0.lists.setDefaultView(listID, viewID: view.id)
            notice = "“\(view.name)” opens first for you."
        }
    }

    func makeDefaultForEveryone(_ view: ViewItem) async {
        await perform {
            _ = try await $0.lists.setDefaultViewForEveryone(listID, viewID: view.id)
            views = try await $0.lists.views(listID)
        }
    }

    /// Sets a view's kind-specific field (kanban field, date field, cover field, parent field).
    func setViewField(_ key: String, _ field: String) async {
        await saveViewSetting(key, .string(field))
        if !canEditView, let view = currentView {
            // Local only: keep the choice on the in-memory view so the board can use it.
            var copy = view
            copy.config = view.config(setting: key, to: .string(field))
            replaceView(copy)
            configureContent(reloadRows: true)
        }
    }

    // MARK: Content

    /// Builds (or updates) the table model for a table view, or reloads board rows for the others.
    func configureContent(reloadRows: Bool = false) {
        guard let session, let list else { return }
        if kind == "table" {
            if grid == nil {
                let model = ListGridModel(listID: listID, api: session.lists, query: query)
                model.onSortChange = { [weak self] sort in Task { await self?.applySort(sort) } }
                model.onFocus = { [weak self] row, key in self?.presence?.setFocus(rowID: row?.id, field: key) }
                grid = model
                model.start()
            } else if reloadRows {
                grid?.setQuery(query)
            }
            grid?.isEditable = list.canEditRows
            grid?.groupKey = grouping?.field.key
            grid?.setFields(fields, hidden: hidden, order: currentView?.columnOrder ?? [],
                            widths: (currentView?.config["column_widths"]?.objectValue ?? [:]).compactMapValues { $0.intValue.map(Double.init) })
        } else if reloadRows || boardRows.isEmpty {
            loadBoardRows()
        }
    }

    func loadBoardRows() {
        guard let session else { return }
        boardTask?.cancel()
        let query = query
        boardTask = Task {
            do {
                let result = try await session.lists.allRows(listID, filter: query.filter, sort: query.sort?.parameter, search: query.search,
                                                             limit: Self.boardLimit)
                guard !Task.isCancelled else { return }
                boardRows = result.rows
                boardTruncated = result.truncated
            } catch {
                if !Task.isCancelled { self.error = ILError.from(error) }
            }
        }
    }

    /// Reloads whatever the active view shows.
    func refreshRows() {
        if kind == "table" { grid?.reload() } else { loadBoardRows() }
    }

    /// A board/form edit (kanban drag, inspector Details): saves with If-Match, or returns the conflict to resolve.
    func update(_ row: RowItem, changes: [String: JSONValue]) async -> RowEditConflict? {
        guard let session else { return nil }
        var merged = row.data
        for (key, value) in changes { merged[key] = JSONValue.present(value) }
        let problems = RowValidator.validate(merged, fields: fields, changedKeys: Set(changes.keys))
        guard problems.isEmpty else {
            error = ILError(kind: .api(status: 422, code: "validation_failed"), message: problems.map { key, message in
                "\(fields.first { $0.key == key }?.label ?? key): \(message)"
            }.sorted().joined(separator: "\n"), fields: problems)
            return nil
        }
        do {
            switch try await session.lists.updateRow(listID, row, changes: changes) {
            case .saved(let saved):
                replaceBoardRow(saved)
                if let grid, grid.cache.index(ofRowID: saved.id) != nil {
                    grid.client.noteVersion(saved.version, of: saved.id)
                    grid.cache.replace(GridRow(saved))
                }
                return nil
            case .conflict(let conflicts, let current):
                let server = if let current { current } else { try await session.lists.row(listID, rowID: row.id) }
                replaceBoardRow(server)
                return RowEditConflict(rowID: row.id, conflicts: conflicts, current: server, attempted: changes)
            }
        } catch {
            self.error = ILError.from(error)
            return nil
        }
    }

    func replaceBoardRow(_ row: RowItem) {
        if let index = boardRows.firstIndex(where: { $0.id == row.id }) { boardRows[index] = row }
    }

    /// Resolves a board/form conflict: chosen values are sent with `expect` = the server's values.
    func resolve(_ conflict: RowEditConflict, choices: [String: GridConflictChoice]) async -> RowEditConflict? {
        if conflict.grid != nil, let grid {
            await grid.resolve(conflict, choices: choices)
            return nil
        }
        guard let session else { return nil }
        var changes: [String: JSONValue] = [:]
        var expect: [String: JSONValue] = [:]
        for item in conflict.conflicts {
            switch choices[item.key] ?? .takeTheirs {
            case .takeTheirs: continue
            case .keepMine: changes[item.key] = item.mine ?? .null
            case .merged(let value): changes[item.key] = value
            }
            expect[item.key] = item.theirs ?? .null
        }
        for (key, value) in conflict.attempted where !conflict.conflicts.contains(where: { $0.key == key }) {
            changes[key] = value
            expect[key] = conflict.current.data[key] ?? .null
        }
        guard !changes.isEmpty else { return nil }
        do {
            switch try await session.lists.patchRow(listID, rowID: conflict.rowID, version: conflict.current.version, changes: changes, expect: expect) {
            case .saved(let row):
                replaceBoardRow(row)
                grid?.cache.replace(GridRow(row))
                return nil
            case .conflict(let again, let current):
                let server = if let current { current } else { try await session.lists.row(listID, rowID: conflict.rowID) }
                return RowEditConflict(rowID: conflict.rowID, conflicts: again, current: server, attempted: changes)
            }
        } catch {
            self.error = ILError.from(error)
            return nil
        }
    }

    // MARK: Realtime

    /// Requests `list/<id>`, listens for row/schema/view/sync events and starts presence.
    func connect(_ session: Session) {
        guard listeners.isEmpty else { return }
        self.session = session
        session.requestChannels(["list/\(listID)"], for: "list-\(listID)")
        listeners.append(session.hub.listen("row.") { [weak self] event in self?.handleRowEvent(event) })
        for type in ["schema.changed", "view.changed", "list.synced", "list.sync_failed", "presence"] {
            listeners.append(session.hub.listen(type) { [weak self] event in self?.handle(event) })
        }
        let transport = session.realtime
        let presence = ListPresence(listID: listID, myUserID: session.me.id) { channel, type, data in
            await transport.publish(channel: channel, type: type, data: data)
        }
        self.presence = presence
        presence.start()
    }

    func disconnect() {
        guard let session else { return }
        listeners.forEach(session.hub.stopListening)
        listeners = []
        presence?.stop()
        presence = nil
        session.releaseChannels(for: "list-\(listID)")
        boardTask?.cancel()
    }

    func handleRowEvent(_ event: RealtimeEvent) {
        guard event.channel == "list/\(listID)" else { return }
        lastSynced = Date()
        if kind == "table" { grid?.handle(event) } else { loadBoardRows() }
    }

    func handle(_ event: RealtimeEvent) {
        if event.type == "presence" {
            presence?.receive(event)
            grid?.controller?.setPresence(presence?.markers ?? [:])
            return
        }
        guard event.channel == "list/\(listID)" || event.data?["list_id"]?.stringValue == listID else { return }
        lastSynced = Date()
        switch event.type {
        case "schema.changed":
            // Ignore echoes of a schema version we already have.
            if let version = event.data?["schema_version"]?.intValue, version <= (list?.schemaVersion ?? 0) { return }
            Task { await reloadSchema() }
        case "view.changed":
            Task { await reloadViews() }
        case "list.synced":
            notice = "Refreshed from GitHub."
            refreshRows()
        case "list.sync_failed":
            error = ILError(kind: .api(status: 502, code: "sync_failed"),
                            message: "Refreshing from GitHub failed: \(event.data?["reason"]?.stringValue ?? "unknown reason").")
        default:
            break
        }
    }

    // MARK: Helpers

    private func perform(_ work: (Session) async throws -> Void) async {
        guard let session else { return }
        do {
            try await work(session)
        } catch {
            self.error = ILError.from(error)
            logger.error("List action failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
