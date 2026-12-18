import ILCore
import ILDesign
import ILGrid
import SwiftUI
import UniformTypeIdentifiers

/// A list in its own window (SPECIFICATION.md 8.3): toolbar, breadcrumbs, the active view, inspector and status bar.
public struct ListWindow: View {
    @Environment(Session.self) private var session
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismiss) private var dismiss
    let listID: String
    let openList: ((String) -> Void)?
    let onDeleted: (() -> Void)?

    @State private var model: ListWindowModel
    @State private var sheet: ListSheet?
    @State private var conflict: RowEditConflict?
    @State private var showsInspector = false
    @State private var selectedBoardRowID: String?
    @State private var confirmingDelete = false
    @State private var deletingView: ViewItem?
    @State private var showsFilter = false
    @State private var showsHidden = false
    @State private var showsContributors = false
    @State private var jobs: JobRunner?
    @State private var watching: Bool?
    @State private var hasGitHub: Bool?

    /// - Parameters:
    ///   - openList: opens another list (breadcrumbs, child lists); without it, those links are hidden.
    ///   - onDeleted: called after the list is deleted (the window also dismisses itself).
    public init(listID: String, openList: ((String) -> Void)? = nil, onDeleted: (() -> Void)? = nil) {
        self.listID = listID
        self.openList = openList
        self.onDeleted = onDeleted
        _model = State(initialValue: ListWindowModel(listID: listID))
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let list = model.list {
                toolbar(list)
                Divider()
                if !list.breadcrumbs.isEmpty { breadcrumbs(list) }
                if model.kind != "table" { viewSettingsBar(list) }
                banners
                HStack(spacing: 0) {
                    content(list).frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Drop messages, rows from other lists, or lists on the open window to add them here.
                        .sendToDropTarget(.intoList(id: list.id), isEnabled: list.canEditRows)
                        .sendToDropHost { route in if route.hasPrefix("/lists/"), let id = route.split(separator: "/").last { openList?(String(id)) } }
                    if showsInspector {
                        Divider()
                        ListInspector(model: model, row: inspectorRow) { conflict = $0 }
                            .frame(width: 320)
                    }
                }
                Divider()
                statusBar(list)
            } else if let error = model.error {
                ErrorBanner(error) { Task { await model.load(session) } }.padding()
                Spacer()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 720, minHeight: 420)
        .navigationTitle(model.list?.title ?? "List")
        .task {
            if jobs == nil { jobs = JobRunner(session: session) }
            await model.load(session)
            model.connect(session)
            watching = model.list?.watching
        }
        .onDisappear { model.disconnect() }
        .onChange(of: model.grid?.conflict) { _, new in if let new { conflict = new; model.grid?.conflict = nil } }
        .onChange(of: model.presence?.peers) { _, _ in model.grid?.controller?.setPresence(model.presence?.markers ?? [:]) }
        .onChange(of: model.search) { _, _ in
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                model.configureContent(reloadRows: true)
            }
        }
        .sheet(item: $sheet) { sheet in sheetContent(sheet) }
        .sheet(item: $conflict) { conflict in
            ConflictSheet(conflict: conflict, fields: model.fields) { choices in
                Task { if let again = await model.resolve(conflict, choices: choices) { self.conflict = again } }
            }
        }
        .confirmationDialog("Delete “\(model.list?.title ?? "")”?", isPresented: $confirmingDelete) {
            Button("Delete List", role: .destructive) { Task { await deleteList() } }
                .accessibilityIdentifier("list-delete-confirm")
        } message: {
            Text(model.list?.isGitHub == true
                 ? "It moves to Deleted for 30 days. The GitHub issues stay open."
                 : "It moves to Deleted for 30 days, and you can restore it from there.")
        }
        .confirmationDialog("Delete the view “\(deletingView?.name ?? "")”?",
                            isPresented: Binding(get: { deletingView != nil }, set: { if !$0 { deletingView = nil } })) {
            Button("Delete View", role: .destructive) {
                guard let view = deletingView else { return }
                Task { await model.deleteView(view); deletingView = nil }
            }
            .accessibilityIdentifier("view-delete-confirm")
        }
        // Outermost, so the sheets (Add row) share the window's cached names too.
        .environment(model.references)
        .accessibilityIdentifier("list-window")
    }

    // MARK: Toolbar

    private func toolbar(_ list: ListItem) -> some View {
        HStack(spacing: 8) {
            viewPicker(list)
            Button { sheet = .addRow } label: { Label("Add Row", systemImage: "plus") }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!list.canEditRows || list.isGitHub && list.fields.isEmpty)
                .help("Add a row (⌘↩)")
                .accessibilityIdentifier("list-add-row")
            Button { showsFilter.toggle() } label: {
                Label(model.filter.isEmpty ? "Filter" : "Filter (\(model.filter.conditionCount))", systemImage: "line.3.horizontal.decrease.circle")
            }
            .popover(isPresented: $showsFilter, arrowEdge: .bottom) {
                FilterPopover(initial: model.filter, fields: model.fields) { group in Task { await model.applyFilter(group) } }
            }
            .accessibilityIdentifier("list-filter")
            sortMenu
            groupMenu
            Button { showsHidden.toggle() } label: {
                Label(model.hidden.isEmpty ? "Hide Fields" : "\(model.hidden.count) Hidden", systemImage: "eye.slash")
            }
            .popover(isPresented: $showsHidden, arrowEdge: .bottom) { hideFieldsPopover }
            .accessibilityIdentifier("list-hide-fields")
            if list.canManage {
                Button { sheet = .fields } label: { Label("Fields…", systemImage: "list.bullet.rectangle") }
                    .accessibilityIdentifier("list-fields")
            }
            if list.canManage {
                Button { sheet = .share } label: { Label("Share", systemImage: "person.crop.circle.badge.plus") }
                    .accessibilityIdentifier("list-share")
            }
            Toggle(isOn: Binding(get: { watching ?? false }, set: { on in Task { await setWatching(on) } })) {
                Label(watching == true ? "Watching" : "Watch", systemImage: watching == true ? "eye.fill" : "eye")
            }
            .toggleStyle(.button)
            .help("Get notified about changes to this list")
            .accessibilityIdentifier("list-watch")
            moreMenu(list)
            Spacer()
            TextField("Search rows", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .accessibilityIdentifier("list-search")
            Button { showsInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .accessibilityIdentifier("list-inspector-toggle")
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func viewPicker(_ list: ListItem) -> some View {
        Menu {
            ForEach(model.views) { view in
                Button {
                    model.selectView(view.id)
                } label: {
                    Label(view.name + (view.isDefault ? " (default)" : "") + (view.isShared ? "" : " — personal"),
                          systemImage: model.currentViewID == view.id ? "checkmark" : icon(view.kind))
                }
                .accessibilityIdentifier("view-\(view.name)")
            }
            Divider()
            Menu("New View") {
                ForEach(ViewItem.kinds, id: \.self) { kind in
                    Button(ViewItem.kindName(kind)) { sheet = .viewName(.new(kind: kind)) }
                        .accessibilityIdentifier("view-new-\(kind)")
                }
            }
            .accessibilityIdentifier("view-new")
            if let view = model.currentView {
                Button("Rename View…") { sheet = .viewName(.rename(view)) }
                    .disabled(!model.canEditView)
                    .accessibilityIdentifier("view-rename")
                Button("Fork to Personal View") { Task { await model.forkView(view) } }
                    .accessibilityIdentifier("view-fork")
                if !view.isShared, list.canManage {
                    Button("Share with Everyone") { Task { await model.shareWithEveryone(view) } }
                        .accessibilityIdentifier("view-share-everyone")
                }
                Button("Make My Default") { Task { await model.makeMyDefault(view) } }
                    .accessibilityIdentifier("view-make-default")
                if view.isShared, list.canManage {
                    Button("Make Default for Everyone") { Task { await model.makeDefaultForEveryone(view) } }
                        .accessibilityIdentifier("view-make-default-everyone")
                }
                Divider()
                Button("Delete View…", role: .destructive) { deletingView = view }
                    .disabled(!model.canEditView || model.views.count < 2)
                    .accessibilityIdentifier("view-delete")
            }
        } label: {
            Label(model.currentView?.name ?? "View", systemImage: icon(model.kind))
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityIdentifier("list-view-picker")
    }

    private var sortMenu: some View {
        Menu {
            Button("Manual order") { Task { await model.applySort(nil) } }
                .accessibilityIdentifier("sort-none")
            Divider()
            ForEach(model.fields) { field in
                Menu(field.label) {
                    Button("Ascending") { Task { await model.applySort(GridSort(key: field.key, direction: .ascending)) } }
                        .accessibilityIdentifier("sort-\(field.key)-asc")
                    Button("Descending") { Task { await model.applySort(GridSort(key: field.key, direction: .descending)) } }
                        .accessibilityIdentifier("sort-\(field.key)-desc")
                }
            }
            Divider()
            Button("Recently updated") { Task { await model.applySort(GridSort(key: "updated_at", direction: .descending)) } }
            Button("Recently created") { Task { await model.applySort(GridSort(key: "created_at", direction: .descending)) } }
        } label: {
            Label(model.sort.map { sort in "Sort: \(model.fields.first { $0.key == sort.key }?.label ?? sort.key)" } ?? "Sort",
                  systemImage: "arrow.up.arrow.down")
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityIdentifier("list-sort")
    }

    private var groupMenu: some View {
        Menu {
            Button("None") { Task { await model.applyGroup(nil) } }
            ForEach(model.fields.filter { ["select", "priority", "user", "boolean", "date", "rating", "text"].contains($0.type) }) { field in
                Button(field.label) { Task { await model.applyGroup(field.key) } }
                    .accessibilityIdentifier("group-\(field.key)")
            }
        } label: {
            Label(model.groupBy.map { key in "Group: \(model.fields.first { $0.key == key }?.label ?? key)" } ?? "Group",
                  systemImage: "rectangle.3.group")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Group rows by a field. Tables sort by the group field, since the API sorts by one key.")
        .accessibilityIdentifier("list-group")
    }

    private var hideFieldsPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Show fields").font(.headline)
            ForEach(model.fields) { field in
                Toggle(field.label, isOn: Binding(get: { !model.hidden.contains(field.key) }, set: { shown in
                    var hidden = model.hidden
                    if shown { hidden.remove(field.key) } else { hidden.insert(field.key) }
                    Task { await model.applyHidden(hidden) }
                }))
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("hide-field-\(field.key)")
            }
            HStack {
                Button("Show All") { Task { await model.applyHidden([]) } }
                Button("Hide All") { Task { await model.applyHidden(Set(model.fields.dropFirst().map(\.key))) } }
            }
            .controlSize(.small)
        }
        .padding()
        .frame(minWidth: 220)
    }

    private func moreMenu(_ list: ListItem) -> some View {
        Menu {
            if list.canManage {
                Button("Settings…") { sheet = .settings }.accessibilityIdentifier("list-settings")
                Button("Add Child List…") { sheet = .newChild }.accessibilityIdentifier("list-add-child")
                Button("Connect Lists…") { sheet = .connect }.accessibilityIdentifier("list-connect")
            }
            if model.kind == "table", list.canEditRows {
                let selected = Array(model.grid?.selection ?? [])
                Button(selected.count > 1 ? "Delete \(selected.count) Rows (⌘⌫)" : "Delete Selected Row (⌘⌫)") {
                    Task { await model.grid?.delete(rowIndexes: selected) }
                }
                .disabled(selected.isEmpty)
                .accessibilityIdentifier("list-delete-rows")
                Divider()
            }
            Button("Send to…") { sheet = .sendTo(.lists([list.id])) }.accessibilityIdentifier("list-send-to")
            if model.kind == "table" {
                let rows = model.grid?.selectedRows.map(\.id) ?? []
                Button(rows.count > 1 ? "Send \(rows.count) Rows to…" : "Send Selected Row to…") {
                    sheet = .sendTo(.rows(listID: list.id, ids: rows))
                }
                .disabled(rows.isEmpty)
                .keyboardShortcut("s", modifiers: [.command, .option])
                .accessibilityIdentifier("rows-send-to")
            }
            Button("Duplicate…") { sheet = .duplicate }.accessibilityIdentifier("list-duplicate")
            if list.canManage {
                Button("Save as Template…") { sheet = .saveTemplate }.accessibilityIdentifier("list-save-template")
            }
            if list.isGitHub {
                Divider()
                if hasGitHub == false {
                    Link("Connect GitHub on the website…", destination: URL(string: "https://interlinedlist.com/settings/integrations")!)
                        .accessibilityIdentifier("list-connect-github")
                } else {
                    Button("Refresh from GitHub") { Task { await refreshGitHub() } }.accessibilityIdentifier("list-refresh-github")
                }
            }
            Divider()
            Menu("Export") {
                Button("CSV…") { Task { await export("csv") } }.accessibilityIdentifier("list-export-csv")
                Button("JSON (with schema)…") { Task { await export("json") } }.accessibilityIdentifier("list-export-json")
                Button("Markdown…") { Task { await export("markdown") } }.accessibilityIdentifier("list-export-markdown")
            }
            .accessibilityIdentifier("list-export")
            if list.isOwner {
                Divider()
                Button("Transfer Ownership…") { sheet = .transfer }.accessibilityIdentifier("list-transfer")
                Button("Delete List…", role: .destructive) { confirmingDelete = true }.accessibilityIdentifier("list-delete")
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("More list actions")
        .accessibilityIdentifier("list-more")
        .task(id: list.isGitHub) {
            guard list.isGitHub, hasGitHub == nil else { return }
            hasGitHub = (try? await session.integrations.list())?.contains { $0.platform == "github" } ?? false
        }
    }

    // MARK: Breadcrumbs and view settings

    private func breadcrumbs(_ list: ListItem) -> some View {
        HStack(spacing: 4) {
            ForEach(list.breadcrumbs) { crumb in
                if let openList {
                    Button(crumb.title) { openList(crumb.id) }.buttonStyle(.link)
                } else {
                    Text(crumb.title).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            Text(list.title).fontWeight(.medium)
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("list-breadcrumbs")
    }

    @ViewBuilder private func viewSettingsBar(_ list: ListItem) -> some View {
        let (key, label, types): (String, String, [String]) = switch model.kind {
        case "kanban": ("kanban_field", "Columns", ["select", "priority", "user"])
        case "calendar": ("date_field", "Date field", ["date", "datetime"])
        case "gallery": ("cover_field", "Cover", ["image"])
        default: ("parent_field", "Parent link", ["list_ref"])
        }
        let current: String? = switch model.kind {
        case "kanban": model.currentView?.kanbanField
        case "calendar": model.currentView?.dateField
        case "gallery": model.currentView?.coverField
        default: model.currentView?.parentField
        }
        let candidates = model.fields.filter { types.contains($0.type) }
        HStack {
            Picker(label, selection: Binding(get: { current ?? "" }, set: { value in Task { await model.setViewField(key, value) } })) {
                if current == nil { Text("Choose…").tag("") }
                ForEach(candidates) { Text($0.label).tag($0.key) }
            }
            .fixedSize()
            .disabled(candidates.isEmpty)
            .accessibilityIdentifier("view-field-picker")
            if candidates.isEmpty {
                Text("Add a \(types.map { FieldItem.typeNames[$0] ?? $0 }.joined(separator: " or ")) field to use this view.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.boardTruncated {
                Text("Showing the first \(ListWindowModel.boardLimit) rows. Filter to narrow it down.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var banners: some View {
        if let error = model.error {
            ErrorBanner(error) { model.error = nil }.padding(.horizontal).padding(.top, 6)
        }
        if let message = model.grid?.message {
            HStack(alignment: .top) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).textSelection(.enabled)
                Spacer()
                Button("Dismiss") { model.grid?.message = nil }.controlSize(.small)
            }
            .padding(8)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal)
            .padding(.top, 6)
            .accessibilityIdentifier("grid-message")
        }
        if let notice = model.notice {
            HStack {
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
                Text(notice)
                Spacer()
                Button("OK") { model.notice = nil }.controlSize(.small)
            }
            .padding(8)
            .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal)
            .padding(.top, 6)
            .accessibilityIdentifier("list-notice")
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ list: ListItem) -> some View {
        switch model.kind {
        case "kanban":
            KanbanBoard(model: model, selection: $selectedBoardRowID) { conflict = $0 }
        case "calendar":
            CalendarMonthView(model: model, selection: $selectedBoardRowID) { conflict = $0 }
        case "gallery":
            GalleryGrid(model: model, selection: $selectedBoardRowID)
        case "tree":
            RowTreeView(model: model, selection: $selectedBoardRowID)
        default:
            if let grid = model.grid {
                DataGridView(dataSource: grid.cache, fields: grid.gridFields, sort: model.effectiveSort, grouping: model.grouping,
                             isEditable: list.canEditRows, actions: grid.actions) { controller in
                    grid.controller = controller
                    grid.undoManager = undoManager
                    if let references = model.references {
                        controller.displayText = { [weak references] field, value in references?.display(value, field: field) }
                        controller.customEditor = { [weak references] request in
                            guard let references else { return false }
                            return GridReferenceEditor.present(request, resolver: references)
                        }
                        references.onResolve = { [weak controller] in controller?.refreshVisibleRows() }
                    }
                    controller.setPresence(model.presence?.markers ?? [:])
                }
                .accessibilityIdentifier("list-table")
            }
        }
    }

    private var inspectorRow: RowItem? {
        if model.kind == "table" { return model.grid?.selectedRows.first }
        return model.boardRows.first { $0.id == selectedBoardRowID }
    }

    // MARK: Status bar

    private func statusBar(_ list: ListItem) -> some View {
        HStack(spacing: 10) {
            let shown = model.kind == "table" ? (model.grid?.cache.rowCount ?? 0) : model.boardRows.count
            let estimate = model.kind == "table" && model.grid?.cache.isCountExact == false
            Text("\(list.rowCount) row\(list.rowCount == 1 ? "" : "s")")
                .accessibilityIdentifier("list-row-count")
            if !model.filter.isEmpty || !model.search.isEmpty {
                Text("· filtered \(shown)\(estimate ? "+" : "")").accessibilityIdentifier("list-filtered-count")
            }
            if let selected = model.grid?.selection.count, selected > 0, model.kind == "table" {
                Text("· \(selected) selected")
            }
            if let peers = model.presence?.peers, !peers.isEmpty {
                HStack(spacing: -6) {
                    ForEach(peers) { peer in
                        AvatarView(name: peer.name, size: 18).help("\(peer.name) is here")
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(peers.count) other \(peers.count == 1 ? "person" : "people") here")
                .accessibilityIdentifier("list-presence")
            }
            Button { showsContributors.toggle() } label: { Image(systemName: "person.2") }
                .buttonStyle(.borderless)
                .help("Contributors")
                .popover(isPresented: $showsContributors) { ContributorsPopover(listID: list.id) }
                .accessibilityIdentifier("list-contributors")
            Spacer()
            if let pending = model.grid?.editor.pendingCount, pending > 0 { ProgressView().controlSize(.mini); Text("Saving…") }
            if let synced = model.lastSynced {
                Text("Synced \(synced.formatted(date: .omitted, time: .shortened))")
            }
            Circle().fill(session.realtimeState == .connected ? .green : .orange).frame(width: 7, height: 7)
                .help(session.realtimeState == .connected ? "Live" : "Not live: changes from others appear when you refresh")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("list-status")
    }

    // MARK: Sheets

    @ViewBuilder private func sheetContent(_ sheet: ListSheet) -> some View {
        if let list = model.list {
            switch sheet {
            case .sendTo(let source):
                SendToSheet(source: source) { route in if let id = route.split(separator: "/").last, route.hasPrefix("/lists/") { openList?(String(id)) } }
            case .addRow:
                AddRowSheet(list: list, afterRowID: model.kind == "table" ? model.grid?.selectedRows.last?.id : nil) { row in
                    model.grid?.noteLocal([row.id])
                    model.refreshRows()
                    Task { await refreshListCounts() }
                }
            case .fields:
                FieldsSheet(list: list, archived: model.archivedFields) { Task { await model.reloadSchema() } }
            case .share:
                ShareSheet(kind: .lists, id: list.id, title: list.title, watching: watching) { Task { await model.load(session) } }
            case .settings:
                ListSettingsSheet(list: list) { Task { await model.load(session) } }
            case .duplicate:
                DuplicateListSheet(list: list) { copy in openList?(copy.id) }
            case .saveTemplate:
                SaveTemplateSheet(list: list)
            case .transfer:
                TransferListSheet(list: list) { Task { await model.load(session) } }
            case .connect:
                ConnectListsSheet(list: list)
            case .newChild:
                NewListSheet(folderID: list.folderID, parentListID: list.id) { child in openList?(child.id) }
            case .viewName(let purpose):
                ViewNameSheet(purpose: purpose, canShare: list.canManage) { name, shared in
                    switch purpose {
                    case .new(let kind): await model.createView(name: name, kind: kind, shared: shared)
                    case .rename(let view): await model.renameView(view, to: name)
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func setWatching(_ on: Bool) async {
        do {
            if on { try await session.sharing.watch(.lists, listID) } else { try await session.sharing.unwatch(.lists, listID) }
            watching = on
        } catch {
            model.error = ILError.from(error)
        }
    }

    private func refreshGitHub() async {
        do {
            try await session.lists.refreshFromGitHub(listID)
            model.notice = "Refreshing from GitHub…"
        } catch {
            model.error = ILError.from(error)
        }
    }

    private func refreshListCounts() async {
        await model.reloadSchema()
    }

    private func export(_ format: String) async {
        guard let list = model.list else { return }
        let (type, ext): (UTType, String) = switch format {
        case "json": (.json, "json")
        case "markdown": (UTType(filenameExtension: "md") ?? .plainText, "md")
        default: (.commaSeparatedText, "csv")
        }
        do {
            let result = try await session.lists.export(list.id, format: format)
            if let text = result.text {
                try ExportSaver.save(text: text, suggestedName: "\(list.title).\(ext)", type: type)
            } else if let jobID = result.jobID, let jobs {
                let job = try await jobs.follow(jobID, kind: .export, title: "Export of \(list.title)")
                if let url = job.downloadURL { try await ExportSaver.download(url, suggestedName: "\(list.title).\(ext)", type: type) }
            }
        } catch {
            model.error = ILError.from(error)
        }
    }

    private func deleteList() async {
        do {
            try await session.lists.delete(listID)
            onDeleted?()
            dismiss()
        } catch {
            model.error = ILError.from(error)
        }
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "kanban": "rectangle.split.3x1"
        case "calendar": "calendar"
        case "gallery": "square.grid.2x2"
        case "tree": "list.bullet.indent"
        default: "tablecells"
        }
    }
}

/// Sheets the list window presents.
enum ListSheet: Identifiable {
    case addRow, fields, share, settings, duplicate, saveTemplate, transfer, connect, newChild
    case viewName(ViewNamePurpose)
    case sendTo(SendSource)

    var id: String {
        switch self {
        case .addRow: "addRow"
        case .fields: "fields"
        case .share: "share"
        case .settings: "settings"
        case .duplicate: "duplicate"
        case .saveTemplate: "saveTemplate"
        case .transfer: "transfer"
        case .connect: "connect"
        case .newChild: "newChild"
        case .sendTo(let source): "send-\(source)"
        case .viewName(let purpose): "view-\(purpose.id)"
        }
    }
}

/// The filter popover: edits a copy of the rule group and applies it.
struct FilterPopover: View {
    @Environment(\.dismiss) private var dismiss
    @State private var group: RuleGroup
    let fields: [FieldItem]
    let apply: (RuleGroup) -> Void

    init(initial: RuleGroup, fields: [FieldItem], apply: @escaping (RuleGroup) -> Void) {
        _group = State(initialValue: initial)
        self.fields = fields
        self.apply = apply
    }

    var body: some View {
        let problems = group.problems(fieldKeys: Set(fields.map(\.key)))
        VStack(alignment: .leading, spacing: 10) {
            Text("Show rows where").font(.headline)
            ScrollView { RuleGroupBuilder(group: $group, fields: fields).padding(2) }
                .frame(minHeight: 80, maxHeight: 360)
            if let problem = problems.first { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Clear") { group = RuleGroup(); apply(group); dismiss() }
                    .accessibilityIdentifier("filter-clear")
                Spacer()
                Button("Apply") { apply(group); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!problems.isEmpty)
                    .accessibilityIdentifier("filter-apply")
            }
        }
        .padding()
        .frame(width: 560)
        .accessibilityIdentifier("filter-popover")
    }
}

/// Status bar popover: who contributed, most edits first.
struct ContributorsPopover: View {
    @Environment(Session.self) private var session
    let listID: String
    @State private var people: [ListContributorItem]?
    @State private var error: ILError?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Contributors").font(.headline)
            if let people {
                if people.isEmpty { Text("No contributions yet.").foregroundStyle(.secondary) }
                ForEach(people) { person in
                    HStack {
                        AvatarView(name: person.displayName, size: 20)
                        VStack(alignment: .leading) {
                            Text(person.displayName)
                            Text("@\(person.handle)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(person.edits) edit\(person.edits == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if let error {
                Text(error.message).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .padding()
        .frame(width: 280)
        .task {
            do { people = try await session.lists.contributors(listID) } catch { self.error = ILError.from(error) }
        }
    }
}
