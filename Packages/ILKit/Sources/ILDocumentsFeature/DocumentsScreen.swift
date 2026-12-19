import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// The browser's state: scope, folder, search and the listed documents.
@MainActor
@Observable
final class DocumentsBrowserModel {
    var scope: DocumentScope = .mine
    /// `nil` lists every document in the scope.
    var folderID: String?
    var query = ""
    var items: [DocumentItem] = []
    var tree: DocumentTree?
    var error: ILError?
    var isLoading = false

    func load(_ session: Session) async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let page = session.documents.list(scope: scope, folderID: scope == .mine ? folderID : nil, query: query)
            async let tree = session.documents.tree()
            items = try await page.items
            self.tree = try await tree
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    func folderName(_ id: String?) -> String {
        guard let id else { return "" }
        return tree?.folder(id)?.displayName ?? ""
    }
}

/// Documents browser (SPECIFICATION.md 7.1): scopes and folder tree → document list → the open document.
public struct DocumentsScreen: View {
    @Environment(Session.self) private var session
    let openDocument: ((String) -> Void)?
    @State private var model = DocumentsBrowserModel()
    @State private var selection: String?
    @State private var action = ActionState()
    @State private var jobs: JobRunner?
    @State private var showingNew = false
    @State private var showingPowered = false
    @State private var folderSheet: FolderSheet?
    @State private var movingDocument: DocumentItem?
    @State private var movingFolder: DocFolderItem?
    @State private var renamingDocument: DocumentItem?
    @State private var sharing: ShareTarget?
    @State private var deletingFolder: DocFolderItem?
    @State private var quickLook: DocumentItem?

    enum FolderSheet: Identifiable {
        case new(parent: String?), rename(DocFolderItem)
        var id: String {
            switch self {
            case .new(let parent): "new-\(parent ?? "root")"
            case .rename(let folder): "rename-\(folder.id)"
            }
        }
    }

    struct ShareTarget: Identifiable {
        var kind: ShareResourceKind
        var id: String
        var title: String
        var watching: Bool?
    }

    /// - Parameter openDocument: opens a document in its own window; without it the document
    ///   opens in the browser's detail column.
    public init(openDocument: ((String) -> Void)? = nil) {
        self.openDocument = openDocument
    }

    public var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 200, idealWidth: 230, maxWidth: 320)
            documentList.frame(minWidth: 300, idealWidth: 380, maxWidth: 520)
            detail.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Documents")
        .toolbar {
            ToolbarItemGroup {
                Button { showingNew = true } label: { Label("New Document", systemImage: "doc.badge.plus") }
                    .help("New document")
                    .disabled(!session.can(\.createDocument))
                    .accessibilityIdentifier("docs-new")
                Button { folderSheet = .new(parent: model.scope == .mine ? model.folderID : nil) } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .help("New folder")
                .accessibilityIdentifier("docs-new-folder")
                if session.can(\.useAi) {
                    Button { showingPowered = true } label: { Label("Powered Document", systemImage: "sparkles") }
                        .help("Write a new document with AI")
                        .accessibilityIdentifier("docs-powered")
                }
            }
        }
        .task {
            if jobs == nil { jobs = JobRunner(session: session) }
            await model.load(session)
        }
        .task(id: model.query) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await model.load(session)
        }
        .sheet(isPresented: $showingNew) {
            NewDocumentSheet(folderID: model.scope == .mine ? model.folderID : nil) { document in
                Task {
                    await model.load(session)
                    open(document.id)
                }
            }
        }
        .sheet(isPresented: $showingPowered) {
            PoweredDocumentSheet { Task { await model.load(session) } }
        }
        .sheet(item: $folderSheet) { sheet in
            switch sheet {
            case .new(let parent):
                NameSheet(title: parent == nil ? "New Folder" : "New Subfolder", action: "Create", name: "") { name in
                    await perform { _ = try await session.documents.createFolder(name: name, parentID: parent) }
                }
            case .rename(let folder):
                NameSheet(title: "Rename Folder", action: "Rename", name: folder.name) { name in
                    await perform { _ = try await session.documents.renameFolder(folder.id, to: name) }
                }
            }
        }
        .sheet(item: $movingDocument) { document in
            MoveSheet(title: "Move “\(document.title)”", excludedFolders: [], current: document.folderID) { folder in
                _ = await perform { _ = try await session.documents.move(document.id, toFolder: folder) }
            }
        }
        .sheet(item: $movingFolder) { folder in
            MoveSheet(title: "Move “\(folder.displayName)”", excludedFolders: model.tree?.subtree(of: folder.id) ?? [folder.id],
                      current: folder.parentID) { parent in
                _ = await perform { _ = try await session.documents.moveFolder(folder.id, toParent: parent) }
            }
        }
        .sheet(item: $renamingDocument) { document in
            RenameDocumentSheet(document: document) { title in
                await perform { _ = try await session.documents.update(document.id, title: title) }
            }
        }
        .sheet(item: $sharing) { target in
            ShareSheet(kind: target.kind, id: target.id, title: target.title, watching: target.watching) {
                Task { await model.load(session) }
            }
        }
        .sheet(item: $quickLook) { document in
            QuickLookSheet(document: document)
        }
        .confirmationDialog("Delete the folder “\(deletingFolder?.displayName ?? "")”?",
                            isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } })) {
            Button("Delete Folder", role: .destructive) {
                guard let folder = deletingFolder else { return }
                Task {
                    _ = await perform { try await session.documents.deleteFolder(folder.id) }
                    if model.folderID == folder.id { model.folderID = nil }
                    deletingFolder = nil
                    await model.load(session)
                }
            }
            .accessibilityIdentifier("folder-delete-confirm")
        } message: {
            Text("Its documents and subfolders move to the folder above it.")
        }
        .sendToDropHost { route in
            // After sending into a document, Open shows it.
            if route.contains("/doc"), let id = route.split(separator: "/").last { openDocument?(String(id)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Documents")
        .accessibilityIdentifier("documents-screen")
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            List {
                Section {
                    ForEach(DocumentScope.allCases) { scope in
                        Button {
                            model.scope = scope
                            model.folderID = nil
                            Task { await model.load(session) }
                        } label: {
                            Label(scope.title, systemImage: icon(for: scope))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fontWeight(model.scope == scope && model.folderID == nil ? .semibold : .regular)
                        .accessibilityIdentifier("docs-scope-\(scope.rawValue)")
                    }
                }
                Section("Folders") {
                    ForEach(folderChoices(model.tree), id: \.folder.id) { choice in
                        folderRow(choice.folder, depth: choice.depth)
                    }
                }
            }
            .listStyle(.sidebar)
            if let jobs { JobStatusList(runner: jobs).padding(6) }
            planMeter
        }
    }

    private func icon(for scope: DocumentScope) -> String {
        switch scope {
        case .mine: "doc.text"
        case .shared: "person.2"
        case .watching: "eye"
        case .trash: "trash"
        }
    }

    private func folderRow(_ folder: DocFolderItem, depth: Int) -> some View {
        Button {
            model.scope = .mine
            model.folderID = folder.id
            Task { await model.load(session) }
        } label: {
            Label(folder.displayName, systemImage: folder.isTemplates ? "doc.on.doc" : "folder")
                .padding(.leading, CGFloat(depth) * 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(model.folderID == folder.id ? .semibold : .regular)
        .dropDestination(for: String.self) { ids, _ in
            Task {
                for id in ids { _ = await perform { _ = try await session.documents.move(id, toFolder: folder.id) } }
            }
            return true
        }
        .contextMenu {
            Button("New Subfolder…") { folderSheet = .new(parent: folder.id) }
            if !folder.isTemplates {
                Button("Rename…") { folderSheet = .rename(folder) }
                Button("Move…") { movingFolder = folder }
            }
            Button("Share…") { sharing = ShareTarget(kind: .docFolders, id: folder.id, title: folder.displayName, watching: false) }
            Menu("Export") {
                Button("Markdown (zip)") { Task { await exportFolder(folder, format: "md") } }
                Button("HTML") { Task { await exportFolder(folder, format: "html") } }
                Button("PDF") { Task { await exportFolder(folder, format: "pdf") } }
            }
            if !folder.isTemplates {
                Divider()
                Button("Delete…", role: .destructive) { deletingFolder = folder }
            }
        }
        .accessibilityIdentifier("docs-folder-\(folder.displayName)")
    }

    @ViewBuilder
    private var planMeter: some View {
        if let plan = session.plan, plan.plan == .free {
            let limit = max(plan.freeLimits.documents, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(plan.usage.documents) of \(plan.freeLimits.documents) documents").font(.caption)
                ProgressView(value: Double(min(plan.usage.documents, limit)), total: Double(limit))
            }
            .padding(10)
            .help("Templates and documents shared with you don't count; blog posts do.")
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("docs-plan-meter")
        }
    }

    // MARK: List

    private var documentList: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            TextField("Search documents", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .padding(8)
                .accessibilityIdentifier("docs-search")
            if let error = model.error ?? action.error {
                ErrorBanner(error) { Task { await model.load(session) } }.padding(.horizontal, 8)
            }
            if model.scope == .trash {
                Text("Documents in Trash are deleted permanently after 30 days. Restoring counts toward your plan's allowance.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            List(selection: $selection) {
                ForEach(model.items) { document in
                    row(document)
                        .tag(document.id)
                        .draggable(document.id)
                        // Dropping messages, rows or lists on a document starts Send to… into it.
                        .sendToDropTarget(.intoDocument(id: document.id, afterHeading: nil),
                                          isEnabled: document.canEdit && model.scope != .trash)
                        .contextMenu { menu(for: document) }
                }
            }
            .onKeyPress(.space) {
                guard let id = selection, let document = model.items.first(where: { $0.id == id }) else { return .ignored }
                quickLook = document
                return .handled
            }
            .dropDestination(for: URL.self) { urls, _ in
                Task { await importFiles(urls) }
                return true
            }
            .overlay {
                if model.items.isEmpty && !model.isLoading && model.error == nil {
                    PlaceholderView(model.query.isEmpty ? "No documents" : "No matches", systemImage: "doc.text",
                                    message: model.scope == .mine && model.query.isEmpty ? "Create one with New Document, or drop Markdown files here." : nil)
                }
            }
            .accessibilityIdentifier("docs-list")
        }
    }

    private func row(_ document: DocumentItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(document.title).fontWeight(.medium).lineLimit(1)
                if document.isPublished {
                    Text("Blog").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
                Spacer()
                TimeLabel(document.updatedAt).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if !model.folderName(document.folderID).isEmpty {
                    Label(model.folderName(document.folderID), systemImage: "folder")
                }
                Text(DocumentVisibility(rawValue: document.visibility)?.title ?? document.visibility)
                if !document.isOwner, let handle = document.ownerHandle { Text("@\(handle)") }
                Text(document.myRole.title)
                if let words = document.wordCount { Text("\(words) words") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("doc-row-\(document.title)")
    }

    @ViewBuilder
    private func menu(for document: DocumentItem) -> some View {
        if model.scope == .trash {
            Button("Restore") {
                Task { _ = await perform { _ = try await session.documents.restore(document.id) } }
            }
            .accessibilityIdentifier("doc-restore")
        } else {
            if let openDocument { Button("Open in New Window") { openDocument(document.id) } }
            if document.canManage {
                Button("Rename…") { renamingDocument = document }
                Button("Move…") { movingDocument = document }
                Button("Share…") { sharing = ShareTarget(kind: .documents, id: document.id, title: document.title, watching: document.watching) }
            }
            Button(document.watching ? "Stop Watching" : "Watch") {
                Task {
                    _ = await perform {
                        if document.watching { try await session.sharing.unwatch(.documents, document.id) }
                        else { try await session.sharing.watch(.documents, document.id) }
                    }
                }
            }
            Button("Quick Look") { quickLook = document }
            Button("Export Markdown…") { Task { await exportDocument(document, format: "md") } }
            Button("Export HTML…") { Task { await exportDocument(document, format: "html") } }
            if document.isOwner {
                Divider()
                Button("Move to Trash", role: .destructive) {
                    Task {
                        _ = await perform { try await session.documents.delete(document.id) }
                        if selection == document.id { selection = nil }
                    }
                }
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let selection, model.scope != .trash {
            DocumentWindow(documentID: selection, onDeleted: { self.selection = nil }) {
                Task { await model.load(session) }
            }
        } else if let selection, let document = model.items.first(where: { $0.id == selection }) {
            QuickLookSheet(document: document, isSheet: false)
        } else {
            PlaceholderView("Choose a document", systemImage: "doc.text")
        }
    }

    // MARK: Actions

    private func open(_ id: String) {
        selection = id
    }

    /// Runs an action, then reloads the browser. Returns whether it succeeded.
    @discardableResult
    private func perform(_ work: @MainActor () async throws -> Void) async -> Bool {
        await action.run(work)
        await model.load(session)
        return action.error == nil
    }

    private func exportDocument(_ document: DocumentItem, format: String) async {
        await action.run {
            guard case .text(let text) = try await session.documents.export(document.id, format: format) else { return }
            try ExportSaver.save(text: text, suggestedName: "\(document.title).\(format)",
                                 type: format == "html" ? .html : UTType(filenameExtension: "md") ?? .plainText)
        }
    }

    private func exportFolder(_ folder: DocFolderItem, format: String) async {
        guard let jobs else { return }
        await action.run {
            _ = try await jobs.run("\(folder.displayName) export") { try await session.documents.exportFolder(folder.id, format: format) }
        }
    }

    /// Markdown files dropped from Finder become documents.
    private func importFiles(_ urls: [URL]) async {
        await perform {
            for url in urls where ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()) {
                let markdown = try String(contentsOf: url, encoding: .utf8)
                _ = try await session.documents.create(title: url.deletingPathExtension().lastPathComponent,
                                                       folderID: model.scope == .mine ? model.folderID : nil, markdown: markdown)
            }
        }
    }
}

/// Rename a document (titles up to 200 characters).
struct RenameDocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let document: DocumentItem
    let commit: (String) async -> Bool
    @State private var title = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Document").font(.headline)
            TextField("Title", text: $title).textFieldStyle(.roundedBorder).accessibilityIdentifier("rename-title")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") { Task { if await commit(title) { dismiss() } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || title.count > 200)
                    .accessibilityIdentifier("rename-save")
            }
        }
        .padding()
        .frame(width: 380)
        .onAppear { title = document.title }
    }
}

/// Quick Look of the rendered Markdown (spacebar in the list; read-only for Trash).
struct QuickLookSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let document: DocumentItem
    var isSheet = true
    @State private var markdown: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(document.title).font(.title3.bold())
                Spacer()
                if isSheet { Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            ScrollView {
                if let markdown { MarkdownDocumentView(markdown) } else { ProgressView() }
            }
        }
        .padding()
        .frame(minWidth: 480, minHeight: 360)
        .task { markdown = (try? await session.documents.document(document.id))?.markdown ?? "" }
        .accessibilityIdentifier("doc-quick-look")
    }
}
