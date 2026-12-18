import AppKit
import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// One document: title, Markdown editor with formatting toolbar and live preview, autosave status,
/// comments and versions, sharing, export, print and publishing (SPECIFICATION.md 7.3–7.12).
public struct DocumentWindow: View {
    @Environment(Session.self) private var session
    let documentID: String
    let onDeleted: () -> Void
    let onChanged: () -> Void

    /// - Parameters:
    ///   - onDeleted: called after the document moves to Trash (close the window or clear the selection).
    ///   - onChanged: called after metadata changes (rename, move, visibility, publish) so a browser can refresh.
    public init(documentID: String, onDeleted: @escaping () -> Void = {}, onChanged: @escaping () -> Void = {}) {
        self.documentID = documentID
        self.onDeleted = onDeleted
        self.onChanged = onChanged
    }

    public var body: some View {
        DocumentEditorView(session: session, documentID: documentID, onDeleted: onDeleted, onChanged: onChanged)
            .id(documentID)
    }
}

enum InspectorPane: String, CaseIterable, Identifiable {
    case comments, versions
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct DocumentEditorView: View {
    let session: Session
    let onDeleted: () -> Void
    let onChanged: () -> Void
    @State private var editor: DocumentEditor
    @State private var controller = EditorTextController()
    @State private var jobs: JobRunner
    @State private var action = ActionState()
    @State private var inspector: InspectorPane?
    @State private var sendSource: SendSource?
    @State private var showPreview = true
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

    init(session: Session, documentID: String, onDeleted: @escaping () -> Void, onChanged: @escaping () -> Void) {
        self.session = session
        self.onDeleted = onDeleted
        self.onChanged = onChanged
        _editor = State(initialValue: DocumentEditor(session: session, documentID: documentID))
        _jobs = State(initialValue: JobRunner(session: session))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !writingMode { header; Divider(); formatBar; Divider() }
            if let error = action.error { ErrorBanner(error).padding(8) }
            if let warning = editor.sizeWarning {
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
        .task {
            await editor.open()
            draftTitle = editor.document?.title ?? ""
        }
        .onDisappear { Task { await editor.close() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            Task { await editor.flush() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            Task { await editor.flush() }
        }
        .sheet(isPresented: Binding(get: { editor.conflict != nil }, set: { _ in })) {
            if let conflict = editor.conflict { MergeSheet(conflict: conflict) { resolution in Task { await editor.resolve(resolution) } } }
        }
        .sheet(item: Binding(get: { sendSource.map(SendSourceBox.init) }, set: { sendSource = $0?.source })) { box in
            SendToSheet(source: box.source).environment(session)
        }
        .sheet(isPresented: $showingShare) {
            if let document = editor.document {
                ShareSheet(kind: .documents, id: document.id, title: document.title, watching: document.watching) {
                    Task { await refreshMetadata() }
                }
            }
        }
        .sheet(isPresented: $showingMove) {
            MoveSheet(title: "Move “\(editor.document?.title ?? "")”", excludedFolders: [], current: editor.document?.folderID) { folder in
                await perform { editor.updateMetadata(try await session.documents.move(editor.documentID, toFolder: folder)); onChanged() }
            }
        }
        .sheet(isPresented: $showingPublish) {
            if let document = editor.document {
                PublishSheet(document: document) { updated in editor.updateMetadata(updated); onChanged() }
            }
        }
        .sheet(isPresented: Binding(get: { imageFile != nil }, set: { if !$0 { imageFile = nil } })) {
            AltTextPrompt(alt: $imageAlt) { confirmed in
                let file = imageFile
                imageFile = nil
                if confirmed, let file { Task { await uploadImage(file, alt: imageAlt) } }
            }
        }
        .confirmationDialog("Move “\(editor.document?.title ?? "")” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                Task { await perform { try await session.documents.delete(editor.documentID); onChanged(); onDeleted() } }
            }
        } message: {
            Text("You can restore it from Trash until it's permanently removed.")
        }
        .accessibilityIdentifier("document-window")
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
                Text(editor.document?.title ?? "Loading…")
                    .font(.title2.bold())
                    .lineLimit(1)
                    .onTapGesture(count: 2) { if editor.document?.canManage == true { startRename() } }
                    .accessibilityIdentifier("doc-title")
                if editor.document?.isPublished == true {
                    Text("Blog").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
            }
            saveStatus
            Spacer()
            if let document = editor.document {
                if document.canManage {
                    Button { showingShare = true } label: { Label("Share", systemImage: "person.crop.circle.badge.plus") }
                        .accessibilityIdentifier("doc-share")
                }
                if document.isOwner {
                    Button(document.isPublished ? "Blog Post" : "Publish") { showingPublish = true }
                        .accessibilityIdentifier("doc-publish")
                }
                moreMenu(document)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var saveStatus: some View {
        HStack(spacing: 4) {
            switch editor.status {
            case .saving: ProgressView().controlSize(.small)
            case .notSaved, .paused: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            default: EmptyView()
            }
            Text(editor.status.title)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("doc-save-status")
            if case .notSaved(let reason) = editor.status {
                Text("· \(reason)").foregroundStyle(.secondary).lineLimit(1)
                if editor.conflict == nil {
                    Button("Retry") { Task { await editor.retry() } }.accessibilityIdentifier("doc-save-retry")
                }
            }
            if case .paused(let reason) = editor.status { Text("· \(reason)").foregroundStyle(.secondary) }
        }
        .font(.callout)
    }

    private func moreMenu(_ document: DocumentItem) -> some View {
        Menu {
            Button("Send to…") { sendSource = .document(document.id) }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .accessibilityIdentifier("doc-send-to")
            Button("Send Selection…") { sendSource = .selection(controller.selectedText) }
                .disabled(controller.selectedText.isEmpty)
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
            .disabled(!editor.canEdit || !editor.isLoaded)
            Divider().frame(height: 16)
            Button { controller.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .help("Undo").accessibilityLabel("Undo")
            Button { controller.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .help("Redo").accessibilityLabel("Redo")
            Spacer()
            Toggle(isOn: $showPreview) { Image(systemName: "rectangle.split.2x1") }
                .toggleStyle(.button).help("Show Preview").accessibilityIdentifier("doc-toggle-preview")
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
            .disabled(!(editor.document?.canComment ?? false))
            .accessibilityIdentifier("doc-add-comment")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func formatButton(_ action: MarkdownAction, key: KeyEquivalent? = nil) -> some View {
        let button = Button { controller.apply(action) } label: { Image(systemName: action.systemImage) }
            .help(action.title)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("format-\(action.rawValue)")
        return Group {
            if let key { button.keyboardShortcut(key, modifiers: .command) } else { button }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let error = editor.error, !editor.isLoaded {
            ErrorBanner(error) { Task { await editor.open() } }.padding()
            Spacer()
        } else if !editor.isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                MarkdownTextView(text: $editor.text, isEditable: editor.canEdit, controller: controller)
                    .frame(minWidth: 280, maxWidth: writingMode ? 760 : .infinity, maxHeight: .infinity)
                    .frame(maxWidth: .infinity)
                if showPreview && !writingMode {
                    ScrollView {
                        MarkdownDocumentView(editor.text) { NSWorkspace.shared.open($0) }
                            .padding(16)
                    }
                    .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("doc-preview")
                }
                if let inspector, !writingMode {
                    Group {
                        switch inspector {
                        case .comments:
                            CommentsPane(documentID: editor.documentID, document: editor.document, markdown: editor.text,
                                         selection: controller.selectedText, addRequest: commentRequest)
                        case .versions:
                            VersionsPane(documentID: editor.documentID, canEdit: editor.canEdit, current: editor.text,
                                         stamp: editor.versionsStamp)
                        }
                    }
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
                }
            }
        }
    }

    // MARK: Actions

    private func perform(_ work: @MainActor () async throws -> Void) async {
        await action.run(work)
    }

    private func startRename() {
        draftTitle = editor.document?.title ?? ""
        renaming = true
    }

    private func rename() async {
        let title = draftTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        await perform {
            editor.updateMetadata(try await session.documents.update(editor.documentID, title: title))
            renaming = false
            onChanged()
        }
    }

    private func refreshMetadata() async {
        if let document = try? await session.documents.document(editor.documentID) { editor.updateMetadata(document) }
        onChanged()
    }

    private func exportText(_ format: String) async {
        await editor.flush()
        await perform {
            guard case .text(let text) = try await session.documents.export(editor.documentID, format: format) else { return }
            let name = editor.document?.title ?? "Document"
            try ExportSaver.save(text: text, suggestedName: "\(name).\(format)", type: format == "html" ? .html : UTType(filenameExtension: "md") ?? .plainText)
        }
    }

    private func exportPDF() async {
        await editor.flush()
        let title = editor.document?.title ?? "Document"
        await perform {
            _ = try await jobs.run(title) {
                guard case .job(let id) = try await session.documents.export(editor.documentID, format: "pdf") else {
                    throw ILError(kind: .unexpected, message: "The PDF export didn't start.")
                }
                return id
            }
        }
    }

    /// Native print of the rendered document (the print panel includes Save as PDF).
    private func print() {
        let width: CGFloat = 540
        let hosting = NSHostingView(rootView: MarkdownDocumentView(editor.text).padding(24).frame(width: width).environment(\.colorScheme, .light))
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: width, height: max(hosting.fittingSize.height, 100)))
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let operation = NSPrintOperation(view: hosting, printInfo: info)
        operation.jobTitle = editor.document?.title ?? "Document"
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

    private func uploadImage(_ file: URL, alt: String) async {
        await perform {
            let data = try Data(contentsOf: file)
            let id = try await session.media.upload(data, filename: file.lastPathComponent,
                                                    contentType: MediaService.contentType(for: file), purpose: "document")
            if !alt.isEmpty { try await session.media.setAltText(id, alt) }
            let item = try await session.media.waitUntilReady(id)
            guard let url = item.url, item.isReady else { throw ILError(kind: .unexpected, message: "The image couldn't be processed.") }
            controller.insertImage(alt: alt, url: url)
        }
    }
}

/// Alt text for an inserted image.
struct AltTextPrompt: View {
    @Binding var alt: String
    let done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Describe this image").font(.headline)
            TextField("Alt text", text: $alt, axis: .vertical)
                .lineLimit(2...4)
                .accessibilityIdentifier("image-alt")
            Text("Alt text helps people who use screen readers.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction)
                Button("Insert") { done(true) }.keyboardShortcut(.defaultAction).accessibilityIdentifier("image-insert")
            }
        }
        .padding()
        .frame(width: 380)
    }
}

/// The merge sheet: Keep mine / Take theirs / Merge manually (7.3).
struct MergeSheet: View {
    let conflict: DocumentEditor.Conflict
    let resolve: (DocumentEditor.Resolution) -> Void
    @State private var manual: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This document changed elsewhere").font(.title3.bold())
            Text(conflict.message + " Choose what to keep before saving again.").foregroundStyle(.secondary)
            if let manual {
                TextEditor(text: Binding(get: { manual }, set: { self.manual = $0 }))
                    .font(.body.monospaced())
                    .frame(minHeight: 260)
                    .accessibilityIdentifier("merge-editor")
                HStack {
                    Button("Back") { self.manual = nil }
                    Spacer()
                    Button("Use This Text") { resolve(.merged(manual)) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("merge-use")
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    column("Your version", conflict.mine)
                    column("Their version", conflict.theirs)
                }
                .frame(minHeight: 240)
                HStack {
                    Button("Merge Manually…") { manual = conflict.mergeDraft }.accessibilityIdentifier("merge-manual")
                    Spacer()
                    Button("Take Theirs") { resolve(.takeTheirs) }.accessibilityIdentifier("merge-take-theirs")
                    Button("Keep Mine") { resolve(.keepMine) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("merge-keep-mine")
                }
            }
        }
        .padding()
        .frame(minWidth: 640, minHeight: 380)
        .interactiveDismissDisabled()
        .accessibilityIdentifier("merge-sheet")
    }

    private func column(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            ScrollView { Text(text).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .padding(6)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Identifiable wrapper for presenting Send to….
struct SendSourceBox: Identifiable {
    let source: SendSource
    var id: String { "\(source)" }
}
