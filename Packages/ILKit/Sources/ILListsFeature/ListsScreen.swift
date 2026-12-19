import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// Overview filters (`GET /v1/lists?scope=`).
enum ListScope: String, CaseIterable, Identifiable {
    case mine, shared, watching, trash, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mine: "My lists"
        case .shared: "Shared with me"
        case .watching: "Watching"
        case .trash: "Deleted"
        case .all: "All"
        }
    }
    var icon: String {
        switch self {
        case .mine: "person"
        case .shared: "person.2"
        case .watching: "eye"
        case .trash: "trash"
        case .all: "tray.full"
        }
    }
}

enum ListPresentation: String, CaseIterable, Identifiable {
    case cards = "Cards", grid = "Data grid", tree = "Tree", diagram = "Entity diagram"
    var id: String { rawValue }
}

/// The overview's state: scope, folder, search, lists, folders and the graph.
@MainActor
@Observable
final class ListsOverviewModel {
    var scope: ListScope = .mine
    var folderID: String?
    var query = ""
    var presentation: ListPresentation = .cards
    private(set) var lists: [ListItem] = []
    private(set) var folders: [ListFolderItem] = []
    private(set) var graph: JSONValue = [:]
    var error: ILError?
    private(set) var isLoading = false

    func load(_ session: Session) async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let lists = session.lists.lists(scope: scope.rawValue, folderID: scope == .mine ? folderID : nil, query: query.isEmpty ? nil : query)
            async let folders = session.lists.folders()
            self.lists = try await lists
            self.folders = try await folders
            if presentation == .diagram { graph = try await session.lists.graph() }
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    func children(of parent: String?) -> [ListFolderItem] {
        folders.filter { $0.parentID == parent }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Lists nested by parent list (Tree presentation); a list whose parent isn't shown is a root.
    var listTree: [ListTreeNode] {
        let ids = Set(lists.map(\.id))
        func nodes(_ parent: String?, depth: Int) -> [ListTreeNode] {
            lists.filter { ($0.parentListID.flatMap { ids.contains($0) ? $0 : nil }) == parent }.map { list in
                let kids = depth < 16 ? nodes(list.id, depth: depth + 1) : []
                return ListTreeNode(list: list, children: kids.isEmpty ? nil : kids)
            }
        }
        return nodes(nil, depth: 0)
    }
}

struct ListTreeNode: Identifiable {
    var id: String { list.id }
    var list: ListItem
    var children: [ListTreeNode]?
}

/// Lists overview (SPECIFICATION.md 8.1): filters, folders, presentations, Import CSV, New list, the Free-plan
/// meter, and Restore from Deleted.
public struct ListsScreen: View {
    @Environment(Session.self) private var session
    let openList: ((String) -> Void)?
    @State private var model = ListsOverviewModel()
    @State private var openedInline: String?
    @State private var showsNew = false
    @State private var importing = false
    @State private var importFile: ImportFile?
    @State private var folderSheet: FolderSheet?
    @State private var deletingFolder: ListFolderItem?
    @State private var sharing: SharingTarget?
    @State private var action = ActionState()
    @State private var gridSelection: Set<String> = []

    struct ImportFile: Identifiable { let id = UUID(); let name: String; let data: Data }
    struct SharingTarget: Identifiable { var id: String; var kind: ShareResourceKind; var title: String }

    enum FolderSheet: Identifiable {
        case new(parent: String?), rename(ListFolderItem), move(ListFolderItem)
        var id: String {
            switch self {
            case .new(let parent): "new-\(parent ?? "root")"
            case .rename(let folder): "rename-\(folder.id)"
            case .move(let folder): "move-\(folder.id)"
            }
        }
    }

    /// - Parameter openList: opens a list in its own window; without it the list opens in place.
    public init(openList: ((String) -> Void)? = nil) {
        self.openList = openList
    }

    public var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 200, idealWidth: 230, maxWidth: 320)
            main.frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Lists")
        .task { await model.load(session) }
        .task(id: model.query) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await model.load(session)
        }
        .onChange(of: model.presentation) { _, _ in Task { await model.load(session) } }
        .sheet(isPresented: $showsNew) {
            NewListSheet(folderID: model.scope == .mine ? model.folderID : nil) { list in
                Task { await model.load(session); await session.reload() }
                open(list.id)
            }
        }
        .sheet(item: $importFile) { file in
            ImportCSVSheet(fileName: file.name, data: file.data, folderID: model.scope == .mine ? model.folderID : nil) { list in
                Task { await model.load(session); await session.reload() }
                open(list.id)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                importFile = ImportFile(name: url.lastPathComponent, data: try Data(contentsOf: url))
            } catch {
                model.error = ILError.from(error)
            }
        }
        .sheet(item: $folderSheet) { sheet in folderSheetContent(sheet) }
        .sheet(item: $sharing) { target in ShareSheet(kind: target.kind, id: target.id, title: target.title) }
        .confirmationDialog("Delete the folder “\(deletingFolder?.name ?? "")”?",
                            isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } })) {
            Button("Delete Folder", role: .destructive) {
                guard let folder = deletingFolder else { return }
                Task {
                    await action.run { try await session.lists.deleteFolder(folder.id) }
                    if model.folderID == folder.id { model.folderID = nil }
                    deletingFolder = nil
                    await model.load(session)
                }
            }
            .accessibilityIdentifier("folder-delete-confirm")
        } message: {
            Text("Its lists and subfolders move to the folder above it.")
        }
        .sendToDropHost { route in
            if route.hasPrefix("/lists/"), let id = route.split(separator: "/").last { open(String(id)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lists")
        .accessibilityIdentifier("lists-screen")
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(ListScope.allCases) { scope in
                        Button {
                            model.scope = scope
                            model.folderID = nil
                            openedInline = nil
                            Task { await model.load(session) }
                        } label: {
                            Label(scope.title, systemImage: scope.icon).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fontWeight(model.scope == scope && model.folderID == nil ? .semibold : .regular)
                        .accessibilityIdentifier("lists-scope-\(scope.rawValue)")
                    }
                }
                Section {
                    folderRows(parent: nil, depth: 0)
                } header: {
                    HStack {
                        Text("Folders")
                        Spacer()
                        Button { folderSheet = .new(parent: nil) } label: { Image(systemName: "folder.badge.plus") }
                            .buttonStyle(.borderless)
                            .help("New folder")
                            .accessibilityIdentifier("folder-new")
                    }
                }
            }
            .listStyle(.sidebar)
            planMeter
        }
    }

    private func folderRows(parent: String?, depth: Int) -> AnyView {
        AnyView(ForEach(model.children(of: parent)) { folder in
            Button {
                model.scope = .mine
                model.folderID = folder.id
                openedInline = nil
                Task { await model.load(session) }
            } label: {
                Label(folder.name, systemImage: "folder")
                    .padding(.leading, CGFloat(depth) * 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fontWeight(model.folderID == folder.id ? .semibold : .regular)
            .contextMenu {
                Button("New Subfolder…") { folderSheet = .new(parent: folder.id) }
                Button("Rename…") { folderSheet = .rename(folder) }.accessibilityIdentifier("folder-rename")
                Button("Move…") { folderSheet = .move(folder) }
                Button("Share…") { sharing = SharingTarget(id: folder.id, kind: .listFolders, title: folder.name) }
                Divider()
                Button("Delete Folder…", role: .destructive) { deletingFolder = folder }.accessibilityIdentifier("folder-delete")
            }
            .accessibilityIdentifier("folder-row-\(folder.name)")
            if depth < 8 { folderRows(parent: folder.id, depth: depth + 1) }
        })
    }

    @ViewBuilder private var planMeter: some View {
        if let plan = session.plan, plan.plan == .free {
            let limit = max(plan.freeLimits.lists, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(plan.usage.lists) of \(plan.freeLimits.lists) list\(plan.freeLimits.lists == 1 ? "" : "s")").font(.caption)
                ProgressView(value: Double(min(plan.usage.lists, limit)), total: Double(limit))
                if let url = plan.upgradeUrl.flatMap(URL.init(string:)) {
                    Link("Upgrade to Standard", destination: url).font(.caption)
                }
            }
            .padding(10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lists-plan-meter")
        }
    }

    // MARK: Main

    @ViewBuilder private var main: some View {
        if let id = openedInline {
            VStack(spacing: 0) {
                HStack {
                    Button { openedInline = nil; Task { await model.load(session) } } label: { Label("All Lists", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("lists-back")
                    Spacer()
                }
                .padding(6)
                ListWindow(listID: id, openList: { openedInline = $0 }, onDeleted: { openedInline = nil; Task { await model.load(session) } })
                    .id(id)
            }
        } else {
            VStack(spacing: 0) {
                header
                Divider()
                if let error = model.error ?? action.error {
                    ErrorBanner(error) { Task { await model.load(session) } }.padding(.horizontal).padding(.top, 6)
                }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.folderID.flatMap { id in model.folders.first { $0.id == id }?.name } ?? model.scope.title).font(.title2.bold())
            Picker("Presentation", selection: $model.presentation) {
                ForEach(ListPresentation.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("lists-presentation")
            Spacer()
            TextField("Search lists", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .accessibilityIdentifier("lists-search")
            Button { importing = true } label: { Label("Import CSV", systemImage: "square.and.arrow.down") }
                .disabled(!session.can(\.createList))
                .help("Create a list from a .csv or .tsv file")
                .accessibilityIdentifier("lists-import-csv")
            Button { showsNew = true } label: { Label("New List", systemImage: "plus") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!session.can(\.createList))
                .accessibilityIdentifier("lists-new")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        if model.lists.isEmpty && !model.isLoading && model.presentation != .diagram {
            PlaceholderView(model.scope == .trash ? "Nothing Deleted" : "No Lists", systemImage: "list.bullet.rectangle",
                            message: model.scope == .mine ? "Create a list, start from a template, or import a CSV file." : nil)
        } else {
            switch model.presentation {
            case .cards: cards
            case .grid: table
            case .tree: tree
            case .diagram: EntityDiagramView(graph: model.graph) { open($0) }
            }
        }
    }

    private var cards: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 12)], spacing: 12) {
                ForEach(model.lists) { list in card(list) }
            }
            .padding()
        }
    }

    private func card(_ list: ListItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: list.isGitHub ? "chevron.left.forwardslash.chevron.right" : "list.bullet.rectangle").foregroundStyle(.secondary)
                Text(list.title).font(.headline).lineLimit(1)
                Spacer()
                visibilityBadge(list.visibility)
            }
            if let text = list.description, !text.isEmpty { Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            HStack {
                Text("\(list.rowCount) row\(list.rowCount == 1 ? "" : "s")")
                if let role = list.myRole, role != "owner" { Text("· \(role.capitalized)") }
                Spacer()
                if model.scope == .trash {
                    Button("Restore") { Task { await restore(list) } }
                        .controlSize(.small)
                        .accessibilityIdentifier("lists-restore-\(list.title)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .contentShape(Rectangle())
        .onTapGesture(count: 1) { if model.scope != .trash { open(list.id) } }
        .contextMenu { listMenu(list) }
        .sendToDraggable(.list(list.id), isEnabled: model.scope != .trash, title: list.title)
        .sendToDropTarget(.intoList(id: list.id), isEnabled: model.scope != .trash && list.canEditRows)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("list-card-\(list.title)")
    }

    @ViewBuilder private func listMenu(_ list: ListItem) -> some View {
        if model.scope == .trash {
            Button("Restore") { Task { await restore(list) } }
        } else {
            Button("Open") { open(list.id) }
            if list.canManage {
                Menu("Move to Folder") {
                    Button("None") { Task { await move(list, to: nil) } }
                    ForEach(model.folders) { folder in Button(folder.name) { Task { await move(list, to: folder.id) } } }
                }
                Button("Share…") { sharing = SharingTarget(id: list.id, kind: .lists, title: list.title) }
            }
            if list.isOwner {
                Divider()
                Button("Delete List", role: .destructive) {
                    Task {
                        await action.run { try await session.lists.delete(list.id) }
                        await model.load(session)
                        await session.reload()
                    }
                }
            }
        }
    }

    private var table: some View {
        Table(model.lists, selection: $gridSelection) {
            TableColumn("Title") { list in
                Text(list.title)
                    .sendToDraggable(.list(list.id), isEnabled: model.scope != .trash, title: list.title)
                    .accessibilityIdentifier("lists-grid-\(list.title)")
            }
            TableColumn("Rows") { list in Text("\(list.rowCount)").monospacedDigit() }.width(60)
            TableColumn("Visibility") { list in visibilityBadge(list.visibility) }.width(110)
            TableColumn("Role") { list in Text((list.myRole ?? "owner").capitalized) }.width(80)
            TableColumn("Folder") { list in Text(list.folderID.flatMap { id in model.folders.first { $0.id == id }?.name } ?? "") }
            TableColumn("Updated") { list in TimeLabel(list.updatedAt) }.width(100)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let list = model.lists.first(where: { $0.id == id }) { listMenu(list) }
        } primaryAction: { ids in
            if let id = ids.first, model.scope != .trash { open(id) }
        }
        .accessibilityIdentifier("lists-grid")
    }

    private var tree: some View {
        List {
            OutlineGroup(model.listTree, children: \.children) { node in
                HStack {
                    Text(node.list.title)
                    Text("\(node.list.rowCount) rows").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if model.scope == .trash { Button("Restore") { Task { await restore(node.list) } }.controlSize(.small) }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if model.scope != .trash { open(node.list.id) } }
                .contextMenu { listMenu(node.list) }
                .sendToDraggable(.list(node.list.id), isEnabled: model.scope != .trash, title: node.list.title)
                .sendToDropTarget(.intoList(id: node.list.id), isEnabled: model.scope != .trash && node.list.canEditRows)
                .accessibilityIdentifier("lists-tree-\(node.list.title)")
            }
        }
        .accessibilityIdentifier("lists-tree")
    }

    private func visibilityBadge(_ visibility: String) -> some View {
        let (label, icon): (String, String) = switch visibility {
        case "public": ("Public", "globe")
        case "link": ("Link", "link")
        case "org": ("Organization", "building.2")
        default: ("Private", "lock")
        }
        return Label(label, systemImage: icon).font(.caption2).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
    }

    @ViewBuilder private func folderSheetContent(_ sheet: FolderSheet) -> some View {
        switch sheet {
        case .new(let parent):
            FolderNameSheet(title: parent == nil ? "New Folder" : "New Subfolder", action: "Create", name: "",
                            siblings: model.children(of: parent).map(\.name)) { name in
                try await session.lists.createFolder(name: name, parentID: parent)
                await model.load(session)
            }
        case .rename(let folder):
            FolderNameSheet(title: "Rename Folder", action: "Rename", name: folder.name,
                            siblings: model.children(of: folder.parentID).filter { $0.id != folder.id }.map(\.name)) { name in
                try await session.lists.renameFolder(folder.id, name: name)
                await model.load(session)
            }
        case .move(let folder):
            MoveFolderSheet(folder: folder, folders: model.folders) { parent in
                try await session.lists.moveFolder(folder.id, toParent: parent)
                await model.load(session)
            }
        }
    }

    // MARK: Actions

    private func open(_ id: String) {
        if let openList { openList(id) } else { openedInline = id }
    }

    /// Restoring counts toward the Free limit, so it's checked first (8.11).
    private func restore(_ list: ListItem) async {
        if let plan = session.plan, plan.plan == .free, plan.usage.lists >= plan.freeLimits.lists {
            action.error = ILError(kind: .api(status: 403, code: "plan_required"),
                                   message: "Restoring “\(list.title)” would go over the Free plan's \(plan.freeLimits.lists) list\(plan.freeLimits.lists == 1 ? "" : "s"). Delete another list or upgrade to Standard.")
            return
        }
        await action.run { _ = try await session.lists.restore(list.id) }
        await model.load(session)
        await session.reload()
    }

    private func move(_ list: ListItem, to folder: String?) async {
        await action.run { try await session.lists.move(list.id, toFolder: folder) }
        await model.load(session)
    }
}
