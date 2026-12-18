#if IL_YRS
import AppKit
import ILCore
import ILDocEditor
import ILDocModel
import Observation
import SwiftUI

/// The Yjs editor (D-22): `CollaborativeDocumentEditor` (sync, TextKit 2 bridge, awareness) behind
/// the window's backend protocol. Saving is continuous (250 ms batches), so there's no autosave
/// debounce and no merge sheet; a newer `schema_version` opens read-only.
@MainActor
@Observable
final class LiveEditingBackend: DocumentEditingBackend {
    static var schemaVersion: String { DocSchema.version }
    /// Unsent updates survive quit and crash here (the app's container), per account and document.
    static let outbox = FileOutboxStorage.appDefault()

    let documentID: String
    let collaboration: CollaborativeDocumentEditor
    let formatter: any DocumentFormatter
    private(set) var document: DocumentItem?
    private(set) var isLoaded = false
    private(set) var markdown = ""
    private(set) var plainText = ""
    private(set) var versionsStamp = 0
    var error: ILError?
    @ObservationIgnored var onSendDrop: ((SendSource, SendDestination) -> Void)?
    var shouldWarnOnClose: Bool { collaboration.sync.shouldWarnOnClose }

    @ObservationIgnored private let session: Session
    @ObservationIgnored private let liveFormatter = LiveFormatter()
    @ObservationIgnored private let openRoute: (AppRoute) -> Void
    @ObservationIgnored private var listener: UUID?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(session: Session, documentID: String, openRoute: @escaping (AppRoute) -> Void) {
        self.session = session
        self.documentID = documentID
        self.openRoute = openRoute
        collaboration = CollaborativeDocumentEditor(session: session, documentID: documentID, outbox: Self.outbox)
        formatter = liveFormatter
    }

    var bridge: DocumentModelBridge? { collaboration.bridge }
    var canEdit: Bool { isLoaded && !collaboration.sync.isReadOnly }
    var isLive: Bool { true }
    var conflict: DocumentEditor.Conflict? { nil }

    var save: SaveIndicator {
        switch collaboration.sync.status {
        case .loading: SaveIndicator(title: "Opening…", kind: .saving, reason: nil, canRetry: false)
        case .saving: SaveIndicator(title: "Saving…", kind: .saving, reason: nil, canRetry: false)
        case .saved: SaveIndicator(title: "Saved", kind: .idle, reason: nil, canRetry: false)
        case .notSaved(let reason): SaveIndicator(title: "Not saved", kind: .warning, reason: reason, canRetry: true)
        case .offline(let reason): SaveIndicator(title: "Not yet saved", kind: .warning, reason: reason, canRetry: true)
        case .readOnly(let reason): SaveIndicator(title: "Read only", kind: .idle, reason: reason, canRetry: false)
        }
    }

    var readOnlyNotice: String? {
        if case .readOnly(let reason) = collaboration.sync.status, document?.canEdit == true { return reason }
        return nil
    }

    var sizeWarning: String? {
        let bytes = markdown.utf8.count
        if bytes > DocumentService.maxBytes { return "This document is over the 2 MB limit. Shorten it to keep it saving." }
        if bytes >= DocumentService.maxBytes * 9 / 10 { return "This document is close to the 2 MB limit." }
        return nil
    }

    // MARK: Lifecycle

    func open() async {
        error = nil
        if listener == nil {
            let channel = "doc/\(documentID)"
            listener = session.hub.listen("doc.") { [weak self] event in
                guard event.type == "doc.version_created", event.channel == channel || event.channel == "\(channel)/*" else { return }
                self?.versionsStamp += 1
            }
        }
        await collaboration.open()
        if let failure = collaboration.error {
            error = failure
            return
        }
        guard let bridge = collaboration.bridge else { return }
        document = collaboration.sync.metadata
        bridge.textView.setAccessibilityIdentifier("doc-editor")
        bridge.embeds = SessionEmbedProvider(session: session, open: openRoute)
        liveFormatter.bridge = bridge
        bridge.onSendItemsDropped = { [weak self] items, heading in
            guard let self, let source = SendDragItem.source(merging: items) else { return }
            let destination = SendDestination.intoDocument(id: self.documentID, afterHeading: heading)
            guard source.canDrop(into: destination) else { return }
            // Present after the drag session ends.
            Task { @MainActor [weak self] in self?.onSendDrop?(source, destination) }
        }
        collaboration.onDocumentChange = { [weak self] in self?.scheduleRefresh() }
        refreshText()
        isLoaded = true
    }

    func close() async {
        refreshTask?.cancel()
        if let listener { session.hub.stopListening(listener) }
        listener = nil
        await collaboration.close()
    }

    func flush() async { await collaboration.sync.flush() }

    func retry() async {
        await collaboration.sync.catchUp()
        await collaboration.sync.flush()
    }

    func resolve(_ resolution: DocumentEditor.Resolution) async {}

    func updateMetadata(_ updated: DocumentItem) {
        var copy = updated
        copy.markdown = nil
        document = copy
    }

    func showComments(_ comments: [DocCommentItem], onClick: @escaping (String) -> Void) {
        guard let bridge else { return }
        bridge.onCommentClicked = onClick
        bridge.setCommentQuotes(comments.filter { !$0.isResolved && $0.parentID == nil }.compactMap { comment in
            comment.quote.map { (id: comment.id, quote: $0) }
        })
    }

    func editorView(writingMode: Bool) -> AnyView {
        guard let bridge else { return AnyView(ProgressView()) }
        return AnyView(CollaborativeDocumentView(bridge: bridge))
    }

    // MARK: Markdown for the preview, versions and the size guard

    /// Serialising a large document on every keystroke would be wasteful: coalesce to 300 ms.
    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.refreshText()
        }
    }

    private func refreshText() {
        guard let bridge else { return }
        markdown = bridge.markdown
        plainText = bridge.plainText
    }
}

/// The toolbar and Format menu against the Yjs editor.
@MainActor
@Observable
final class LiveFormatter: DocumentFormatter {
    @ObservationIgnored weak var bridge: DocumentModelBridge? {
        didSet {
            bridge?.onSelectionChanged = { [weak self] in self?.selectionStamp += 1 }
            bridge?.onRequestLink = { [weak self] in self?.linkRequest += 1 }
            bridge?.onSendSelection = { [weak self] in self?.sendSelectionRequest += 1 }
            bridge?.onImagePaste = { [weak self] data, name, type in
                self?.pastedImage = PastedImage(data: data, filename: name, contentType: type)
            }
        }
    }
    /// Bumped on every selection change so toolbar state re-renders.
    private(set) var selectionStamp = 0
    /// Bumped by ⌘K and the link button; the window shows the link sheet.
    private(set) var linkRequest = 0
    private(set) var sendSelectionRequest = 0
    private(set) var pastedImage: PastedImage?

    func clearPastedImage() { pastedImage = nil }

    var selectedText: String { _ = selectionStamp; return bridge?.selectedPlainText ?? "" }
    var selectedSource: String { _ = selectionStamp; return bridge?.selectedMarkdown ?? "" }

    func apply(_ action: MarkdownAction) {
        bridge?.perform(action)
        focus()
    }

    func isActive(_ action: MarkdownAction) -> Bool {
        _ = selectionStamp
        return bridge?.isActive(action) ?? false
    }

    func insertImage(alt: String, url: String) { bridge?.insertImage(src: url, alt: alt) }
    func undo() { bridge?.undo() }
    func redo() { bridge?.redo() }
    var usesLinkSheet: Bool { true }
    func currentLink() -> String? { bridge?.linkAtSelection() }
    func setLink(_ href: String?) { bridge?.setLink(href); focus() }
    func moveBlock(up: Bool) { bridge?.moveBlock(up: up) }

    private func focus() {
        guard let view = bridge?.textView else { return }
        view.window?.makeFirstResponder(view)
    }
}
#endif
