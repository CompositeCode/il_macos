import AppKit
import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// One document: title, editor with formatting toolbar, autosave status, comments and versions,
/// sharing, export, print and publishing (SPECIFICATION.md 7.3–7.12). The editor is the Yjs
/// co-editor when this build has it and the server's schema matches (D-22), else the Markdown
/// editor (read-only on a schema mismatch).
public struct DocumentWindow: View {
    @Environment(Session.self) private var session
    @Environment(\.openWindow) private var openWindow
    let documentID: String
    let onDeleted: () -> Void
    let onChanged: () -> Void
    let openRoute: ((AppRoute) -> Void)?

    /// - Parameters:
    ///   - onDeleted: called after the document moves to Trash (close the window or clear the selection).
    ///   - onChanged: called after metadata changes (rename, move, visibility, publish) so a browser can refresh.
    ///   - openRoute: opens an embedded message, list or document. By default documents and lists
    ///     open in their own windows and anything else on the website.
    public init(documentID: String, onDeleted: @escaping () -> Void = {}, onChanged: @escaping () -> Void = {},
                openRoute: ((AppRoute) -> Void)? = nil) {
        self.documentID = documentID
        self.onDeleted = onDeleted
        self.onChanged = onChanged
        self.openRoute = openRoute
    }

    public var body: some View {
        DocumentEditorView(session: session, documentID: documentID, onDeleted: onDeleted, onChanged: onChanged,
                           openRoute: openRoute ?? defaultOpen)
            .id(documentID)
    }

    private func defaultOpen(_ route: AppRoute) {
        switch route {
        case .document(let id): openWindow(id: "document", value: id)
        case .list(let id): openWindow(id: "list", value: id)
        default:
            if let url = DocumentRoutes.webURL(for: route) { NSWorkspace.shared.open(url) }
        }
    }
}

/// Website addresses for routes the document window can't open itself.
enum DocumentRoutes {
    static func webURL(for route: AppRoute) -> URL? {
        let base = "https://interlinedlist.com"
        switch route {
        case .web(let url): return url
        case .message(let handle, let id): return URL(string: "\(base)/@\(handle)/m/\(id)")
        case .profile(let handle): return URL(string: "\(base)/@\(handle)")
        case .list(let id): return URL(string: "\(base)/lists/\(id)")
        case .document(let id): return URL(string: "\(base)/docs/\(id)")
        case .blogPost(let handle, let slug): return URL(string: "\(base)/@\(handle)/blog/\(slug)")
        case .tag(let tag): return URL(string: "\(base)/tags/\(tag)")
        default: return nil
        }
    }
}

enum InspectorPane: String, CaseIterable, Identifiable {
    case comments, versions
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Chooses the editor (Yjs or Markdown, D-22) and shows the window around it.
struct DocumentEditorView: View {
    let session: Session
    let documentID: String
    let onDeleted: () -> Void
    let onChanged: () -> Void
    let openRoute: (AppRoute) -> Void
    @State private var backend: (any DocumentEditingBackend)?

    var body: some View {
        Group {
            if let backend {
                LoadedDocumentView(session: session, backend: backend, onDeleted: onDeleted, onChanged: onChanged)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard backend == nil else { return }
            let made = await DocumentBackendFactory.make(session: session, documentID: documentID, openRoute: openRoute)
            backend = made
            await made.open()
        }
        .onDisappear { if let backend { Task { await backend.close() } } }
        .accessibilityIdentifier("document-window")
    }
}

struct LoadedDocumentView: View {
    let session: Session
    let backend: any DocumentEditingBackend
    let onDeleted: () -> Void
    let onChanged: () -> Void
    @State private var jobs: JobRunner
    @State private var action = ActionState()
    @State private var inspector: InspectorPane?
    @State private var sendRequest: SendSourceBox?
    @State private var showPreview: Bool
    @State private var writingMode = false
    @State private var renaming = false
    @State private var draftTitle = ""
    @State private var showingShare = false
    @State private var showingMove = false
    @State private var showingPublish = false
    @State private var confirmDelete = false
    @State private var imageFile: URL?
    @State private var imageAlt = ""
    @State private var commentRequest = 0
    @State private var linkDraft: String?
    @State private var comments: [DocCommentItem] = []
    @State private var focusedComment: String?

    init(session: Session, backend: any DocumentEditingBackend, onDeleted: @escaping () -> Void, onChanged: @escaping () -> Void) {
        self.session = session
        self.backend = backend
        self.onDeleted = onDeleted
        self.onChanged = onChanged
        _jobs = State(initialValue: JobRunner(session: session))
        // The Yjs editor shows formatting as you type, so its Markdown source pane starts hidden.
        _showPreview = State(initialValue: !backend.isLive)
    }

    private var formatter: any DocumentFormatter { backend.formatter }

    var body: some View {
        VStack(spacing: 0) {
            if !writingMode { header; Divider(); formatBar; Divider() }
            if let error = action.error { ErrorBanner(error).padding(8) }
            if let notice = backend.readOnlyNotice {
                Label(notice, systemImage: "lock").font(.callout).foregroundStyle(.secondary).padding(6)
                    .accessibilityIdentifier("doc-read-only")
            }
            if let warning = backend.sizeWarning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).padding(6)
                    .accessibilityIdentifier("doc-size-warning")
            }
            JobStatusList(runner: jobs).padding(.horizontal, 8)
            content
        }
        .overlay(alignment: .topTrailing) {
            if writingMode {
                Button("Exit Writing Mode") { writingMode = false }
                    .keyboardShortcut(.cancelAction)
                    .padding(8)
                    .accessibilityIdentifier("doc-exit-writing-mode")
            }
        }
        .focusedSceneValue(\.documentFormatActions, DocumentFormatActions(
            formatter: formatter, canEdit: backend.canEdit && backend.isLoaded, insertImage: { pickImage() }))
        .task(id: backend.isLoaded) {
            draftTitle = backend.document?.title ?? ""
            backend.onSendDrop = { source, destination in sendRequest = SendSourceBox(source: source, destination: destination) }
            if backend.isLoaded, backend.isLive { await loadComments() }
        }
        .onChange(of: comments) { showComments() }
        .onChange(of: formatter.linkRequest) { linkDraft = formatter.currentLink() ?? "" }
        .onChange(of: formatter.sendSelectionRequest) { sendSelection() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            Task { await backend.flush() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            Task { await backend.flush() }
        }
        .sheet(isPresented: Binding(get: { backend.conflict != nil }, set: { _ in })) {
            if let conflict = backend.conflict { MergeSheet(conflict: conflict) { resolution in Task { await backend.resolve(resolution) } } }
        }
        .sheet(item: $sendRequest) { box in
            Group {
                if let destination = box.destination {
                    SendToSheet(source: box.source, destination: destination)
                } else {
                    SendToSheet(source: box.source)
                }
            }
            .environment(session)
        }
        .warnBeforeClosing(.init(title: "This document has changes that aren't saved yet",
                                 message: "You're offline. The changes are kept on this Mac and will be saved the next time you open the document while online.")) {
            backend.shouldWarnOnClose
        }
        .sheet(isPresented: Binding(get: { linkDraft != nil }, set: { if !$0 { linkDraft = nil } })) {
            LinkSheet(url: linkDraft ?? "", isEditing: !(linkDraft ?? "").isEmpty) { result in
                linkDraft = nil
                switch result {
                case .set(let url): formatter.setLink(url)
                case .remove: formatter.setLink(nil)
                case .cancel: break
                }
            }
        }
        .sheet(isPresented: $showingShare) {
            if let document = backend.document {
                ShareSheet(kind: .documents, id: document.id, title: document.title, watching: document.watching) {
                    Task { await refreshMetadata() }
                }
            }
        }
        .sheet(isPresented: $showingMove) {
            MoveSheet(title: "Move “\(backend.document?.title ?? "")”", excludedFolders: [], current: backend.document?.folderID) { folder in
                await perform { backend.updateMetadata(try await session.documents.move(backend.documentID, toFolder: folder)); onChanged() }
            }
        }
        .sheet(isPresented: $showingPublish) {
            if let document = backend.document {
                PublishSheet(document: document) { updated in backend.updateMetadata(updated); onChanged() }
            }
        }
        .sheet(isPresented: Binding(get: { formatter.pastedImage != nil }, set: { if !$0 { formatter.clearPastedImage() } })) {
            AltTextPrompt(alt: $imageAlt) { confirmed in
                let image = formatter.pastedImage
                formatter.clearPastedImage()
                if confirmed, let image { Task { await uploadImage(image, alt: imageAlt) } }
            }
            .onAppear { imageAlt = "" }
        }
        .sheet(isPresented: Binding(get: { imageFile != nil }, set: { if !$0 { imageFile = nil } })) {
            AltTextPrompt(alt: $imageAlt) { confirmed in
                let file = imageFile
                imageFile = nil
                if confirmed, let file { Task { await uploadImage(file, alt: imageAlt) } }
            }
        }
        .confirmationDialog("Move “\(backend.document?.title ?? "")” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                Task { await perform { try await session.documents.delete(backend.documentID); onChanged(); onDeleted() } }
            }
        } message: {
            Text("You can restore it from Trash until it's permanently removed.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            if renaming {
                TextField("Title", text: $draftTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(.title2)
                    .onSubmit { Task { await rename() } }
                    .onExitCommand { renaming = false }
                    .accessibilityIdentifier("doc-title-field")
                Button("Rename") { Task { await rename() } }.accessibilityIdentifier("doc-rename-save")
            } else {
                Text(backend.document?.title ?? "Loading…")
                    .font(.title2.bold())
                    .lineLimit(1)
                    .onTapGesture(count: 2) { if backend.document?.canManage == true { startRename() } }
                    .accessibilityIdentifier("doc-title")
                if backend.document?.isPublished == true {
                    Text("Blog").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
            }
            saveStatus
            Spacer()
            if let document = backend.document {
                if document.canManage {
                    Button { showingShare = true } label: { Label("Share", systemImage: "person.crop.circle.badge.plus") }
                        .accessibilityIdentifier("doc-share")
                }
                if document.isOwner {
                    Button(document.isPublished ? "Blog Post" : "Publish") { showingPublish = true }
                        .accessibilityIdentifier("doc-publish")
                }
                Button { sendRequest = SendSourceBox(source: .document(document.id)) } label: { Label("Send to…", systemImage: "paperplane") }
                    .help("Send to…")
                    .accessibilityIdentifier("doc-send-to-toolbar")
                moreMenu(document)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var saveStatus: some View {
        let save = backend.save
        return HStack(spacing: 4) {
            switch save.kind {
            case .saving: ProgressView().controlSize(.small)
            case .warning: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            case .idle: EmptyView()
            }
            Text(save.title)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("doc-save-status")
            if let reason = save.reason, save.kind == .warning {
                Text("· \(reason)").foregroundStyle(.secondary).lineLimit(1)
            }
            if save.canRetry {
                Button("Retry") { Task { await backend.retry() } }.accessibilityIdentifier("doc-save-retry")
            }
        }
        .font(.callout)
    }

    private func moreMenu(_ document: DocumentItem) -> some View {
        Menu {
            Button("Send to…") { sendRequest = SendSourceBox(source: .document(document.id)) }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .accessibilityIdentifier("doc-send-to")
            Button("Send Selection…") { sendSelection() }
                .disabled(formatter.selectedSource.isEmpty)
            Divider()
            Button(document.watching ? "Stop Watching" : "Watch") {
                Task {
                    await perform {
                        if document.watching { try await session.sharing.unwatch(.documents, document.id) }
                        else { try await session.sharing.watch(.documents, document.id) }
                        await refreshMetadata()
                    }
                }
            }
            if document.canManage {
                Button("Rename…") { startRename() }
                Button("Move…") { showingMove = true }
            }
            Divider()
            Button("Export Markdown…") { Task { await exportText("md") } }
            Button("Export HTML…") { Task { await exportText("html") } }
            Button("Export PDF (InterlinedList)…") { Task { await exportPDF() } }
            Button("Print…") { print() }.keyboardShortcut("p")
            if document.isOwner {
                Divider()
                Button("Move to Trash…", role: .destructive) { confirmDelete = true }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .fixedSize()
        .accessibilityIdentifier("doc-more")
    }

    // MARK: Formatting bar

    private var formatBar: some View {
        HStack(spacing: 2) {
            Group {
                ForEach([MarkdownAction.heading1, .heading2, .heading3]) { formatButton($0) }
                Divider().frame(height: 16)
                formatButton(.bold, key: "b")
                formatButton(.italic, key: "i")
                formatButton(.strikethrough)
                formatButton(.inlineCode)
                formatButton(.link, key: "k")
                Divider().frame(height: 16)
                ForEach([MarkdownAction.quote, .bulletList, .numberedList, .taskList, .codeBlock, .rule, .table]) { formatButton($0) }
                Button { pickImage() } label: { Image(systemName: "photo") }
                    .help("Insert Image")
                    .accessibilityLabel("Insert Image")
                    .accessibilityIdentifier("format-image")
            }
            .disabled(!backend.canEdit || !backend.isLoaded)
            Divider().frame(height: 16)
            Button { formatter.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .help("Undo").accessibilityLabel("Undo")
            Button { formatter.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .help("Redo").accessibilityLabel("Redo")
            Spacer()
            Toggle(isOn: $showPreview) { Image(systemName: backend.isLive ? "chevron.left.forwardslash.chevron.right" : "rectangle.split.2x1") }
                .toggleStyle(.button).help(backend.isLive ? "Show Markdown Source" : "Show Preview")
                .accessibilityIdentifier("doc-toggle-preview")
            Toggle(isOn: $writingMode) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .toggleStyle(.button).help("Writing Mode").accessibilityIdentifier("doc-writing-mode")
            Picker("Inspector", selection: $inspector) {
                Text("None").tag(InspectorPane?.none)
                ForEach(InspectorPane.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .labelsHidden()
            .accessibilityIdentifier("doc-inspector")
            Button("Add Comment") {
                inspector = .comments
                commentRequest += 1
            }
            .keyboardShortcut("m", modifiers: [.option, .command])
            .disabled(!(backend.document?.canComment ?? false))
            .accessibilityIdentifier("doc-add-comment")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func formatButton(_ action: MarkdownAction, key: KeyEquivalent? = nil) -> some View {
        let active = formatter.isActive(action)
        let button = Button { formatter.apply(action) } label: {
            Image(systemName: action.systemImage)
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .help(action.title)
        .accessibilityLabel(action.title)
        .accessibilityValue(active ? "On" : "")
        .accessibilityIdentifier("format-\(action.rawValue)")
        return Group {
            if let key { button.keyboardShortcut(key, modifiers: .command) } else { button }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let error = backend.error, !backend.isLoaded {
            ErrorBanner(error) { Task { await backend.open() } }.padding()
            Spacer()
        } else if !backend.isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                backend.editorView(writingMode: writingMode)
                    // The Yjs editor takes drops itself (after the heading under the pointer);
                    // the Markdown editor's drops land here.
                    .dropDestination(for: SendDragItem.self) { items, _ in
                        guard !backend.isLive, backend.canEdit, let source = SendDragItem.source(merging: items) else { return false }
                        let destination = SendDestination.intoDocument(id: backend.documentID, afterHeading: nil)
                        Task { @MainActor in sendRequest = SendSourceBox(source: source, destination: destination) }
                        return true
                    }
                    .frame(minWidth: 280, maxWidth: writingMode ? 760 : .infinity, maxHeight: .infinity)
                    .frame(maxWidth: .infinity)
                if showPreview && !writingMode { sidePane }
                if let inspector, !writingMode {
                    Group {
                        switch inspector {
                        case .comments:
                            CommentsPane(documentID: backend.documentID, document: backend.document, markdown: backend.plainText,
                                         selection: formatter.selectedText, addRequest: commentRequest,
                                         focused: focusedComment) { loaded in comments = loaded }
                        case .versions:
                            VersionsPane(documentID: backend.documentID, canEdit: backend.canEdit, current: backend.markdown,
                                         stamp: backend.versionsStamp)
                        }
                    }
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
                }
            }
        }
    }

    /// The Markdown editor's live preview, or the Yjs editor's Markdown source (read-only).
    @ViewBuilder
    private var sidePane: some View {
        if backend.isLive {
            ScrollView {
                Text(backend.markdown)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("doc-markdown-source")
        } else {
            ScrollView {
                MarkdownDocumentView(backend.markdown) { NSWorkspace.shared.open($0) }
                    .padding(16)
            }
            .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("doc-preview")
        }
    }

    // MARK: Comments

    private func loadComments() async {
        if let loaded = try? await session.documents.comments(backend.documentID, includeResolved: false) { comments = loaded }
    }

    private func showComments() {
        backend.showComments(comments) { id in
            inspector = .comments
            focusedComment = id
        }
    }

    // MARK: Actions

    private func perform(_ work: @MainActor () async throws -> Void) async {
        await action.run(work)
    }

    private func sendSelection() {
        let source = formatter.selectedSource
        guard !source.isEmpty else { return }
        sendRequest = SendSourceBox(source: .selection(source))
    }

    private func startRename() {
        draftTitle = backend.document?.title ?? ""
        renaming = true
    }

    private func rename() async {
        let title = draftTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        await perform {
            backend.updateMetadata(try await session.documents.update(backend.documentID, title: title))
            renaming = false
            onChanged()
        }
    }

    private func refreshMetadata() async {
        if let document = try? await session.documents.document(backend.documentID) { backend.updateMetadata(document) }
        onChanged()
    }

    private func exportText(_ format: String) async {
        await backend.flush()
        await perform {
            guard case .text(let text) = try await session.documents.export(backend.documentID, format: format) else { return }
            let name = backend.document?.title ?? "Document"
            try ExportSaver.save(text: text, suggestedName: "\(name).\(format)", type: format == "html" ? .html : UTType(filenameExtension: "md") ?? .plainText)
        }
    }

    private func exportPDF() async {
        await backend.flush()
        let title = backend.document?.title ?? "Document"
        await perform {
            _ = try await jobs.run(title) {
                guard case .job(let id) = try await session.documents.export(backend.documentID, format: "pdf") else {
                    throw ILError(kind: .unexpected, message: "The PDF export didn't start.")
                }
                return id
            }
        }
    }

    /// Native print of the rendered document (the print panel includes Save as PDF).
    private func print() {
        let width: CGFloat = 540
        let hosting = NSHostingView(rootView: MarkdownDocumentView(backend.markdown).padding(24).frame(width: width).environment(\.colorScheme, .light))
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: width, height: max(hosting.fittingSize.height, 100)))
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let operation = NSPrintOperation(view: hosting, printInfo: info)
        operation.jobTitle = backend.document?.title ?? "Document"
        operation.run()
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        imageAlt = ""
        imageFile = url
    }

    private func uploadImage(_ image: PastedImage, alt: String) async {
        await perform {
            let url = try await DocumentImageUpload.upload(session: session, data: image.data, filename: image.filename,
                                                           contentType: image.contentType, alt: alt)
            formatter.insertImage(alt: alt, url: url)
        }
    }

    private func uploadImage(_ file: URL, alt: String) async {
        await perform {
            let data = try Data(contentsOf: file)
            let url = try await DocumentImageUpload.upload(session: session, data: data, filename: file.lastPathComponent,
                                                           contentType: MediaService.contentType(for: file), alt: alt)
            formatter.insertImage(alt: alt, url: url)
        }
    }
}

/// Uploads an image for a document (`purpose: "document"`, spec 7.3) and returns its URL.
enum DocumentImageUpload {
    @MainActor
    static func upload(session: Session, data: Data, filename: String, contentType: String, alt: String) async throws -> String {
        let id = try await session.media.upload(data, filename: filename, contentType: contentType, purpose: "document")
        if !alt.isEmpty { try await session.media.setAltText(id, alt) }
        let item = try await session.media.waitUntilReady(id)
        guard let url = item.url, item.isReady else { throw ILError(kind: .unexpected, message: "The image couldn't be processed.") }
        return url
    }
}

/// ⌘K over the Yjs editor: add, edit or remove a link.
struct LinkSheet: View {
    enum Result { case set(String), remove, cancel }
    @State var url: String
    let isEditing: Bool
    let done: (Result) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isEditing ? "Edit Link" : "Add Link").font(.headline)
            TextField("https://", text: $url)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
                .accessibilityIdentifier("link-url")
            HStack {
                if isEditing {
                    Button("Remove Link", role: .destructive) { done(.remove) }.accessibilityIdentifier("link-remove")
                }
                Spacer()
                Button("Cancel") { done(.cancel) }.keyboardShortcut(.cancelAction)
                Button(isEditing ? "Update" : "Add") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(LinkInput.normalized(url) == nil)
                    .accessibilityIdentifier("link-save")
            }
        }
        .padding()
        .frame(width: 380)
    }

    private func submit() {
        guard let value = LinkInput.normalized(url) else { return }
        done(.set(value))
    }
}
