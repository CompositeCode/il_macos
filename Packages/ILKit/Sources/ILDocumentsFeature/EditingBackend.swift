import AppKit
import ILCore
import ILDesign
import SwiftUI

/// What the document window needs from an editor, whichever save path it uses (spec 7.3):
/// the Yjs editor (`LiveEditingBackend`, D-22) or the Markdown editor (`MarkdownEditingBackend`,
/// the D-2 fallback). The window's header, toolbar, inspector, sheets and menus only talk to this.
@MainActor
protocol DocumentEditingBackend: AnyObject {
    var documentID: String { get }
    var document: DocumentItem? { get }
    var isLoaded: Bool { get }
    var canEdit: Bool { get }
    var error: ILError? { get }
    var save: SaveIndicator { get }
    /// The content as Markdown: preview, versions diff, print and the size guard.
    var markdown: String { get }
    /// The content as plain text, for telling whether a comment's quote is still there.
    var plainText: String { get }
    /// Bumped by `doc.version_created`, so the Versions pane refreshes live.
    var versionsStamp: Int { get }
    var sizeWarning: String? { get }
    /// Why the document is read-only when the person could otherwise edit it.
    var readOnlyNotice: String? { get }
    var conflict: DocumentEditor.Conflict? { get }
    /// True for the Yjs editor: the side pane shows Markdown source instead of a preview.
    var isLive: Bool { get }
    var formatter: any DocumentFormatter { get }
    /// Closing now would leave edits only on this Mac (offline with unsent changes): ask first.
    var shouldWarnOnClose: Bool { get }
    /// Messages, rows or lists dropped on the editor: start Send to… into this document.
    var onSendDrop: ((SendSource, SendDestination) -> Void)? { get set }

    func open() async
    func close() async
    func flush() async
    func retry() async
    func resolve(_ resolution: DocumentEditor.Resolution) async
    func updateMetadata(_ document: DocumentItem)
    /// Highlights open comments' quotes in the editor (the Yjs editor only).
    func showComments(_ comments: [DocCommentItem], onClick: @escaping (String) -> Void)
    func editorView(writingMode: Bool) -> AnyView
}

/// The save status beside the title: **Saving…**, **Saved**, **Not saved** (reason, Retry).
struct SaveIndicator: Equatable {
    enum Kind: Equatable { case idle, saving, warning }
    var title: String
    var kind: Kind
    var reason: String?
    var canRetry: Bool
}

/// The formatting toolbar and Format menu's target.
@MainActor
protocol DocumentFormatter: AnyObject {
    /// The selection as plain text (comment quotes).
    var selectedText: String { get }
    /// The selection as Markdown (Send selection…).
    var selectedSource: String { get }
    func apply(_ action: MarkdownAction)
    func isActive(_ action: MarkdownAction) -> Bool
    func insertImage(alt: String, url: String)
    func undo()
    func redo()
    /// Whether ⌘K opens the link sheet (`currentLink` / `setLink`) instead of inserting syntax.
    var usesLinkSheet: Bool { get }
    /// Bumped when the editor asks for the link sheet (⌘K, the link button).
    var linkRequest: Int { get }
    func currentLink() -> String?
    func setLink(_ href: String?)
    func moveBlock(up: Bool)
    /// Bumped by the Send to… bubble over a selection.
    var sendSelectionRequest: Int { get }
    /// An image pasted or dropped into the editor, waiting for alt text and upload.
    var pastedImage: PastedImage? { get }
    func clearPastedImage()
}

/// Image data pasted into the editor (uploaded with `purpose: "document"` after the alt prompt).
struct PastedImage: Equatable {
    var data: Data
    var filename: String
    var contentType: String
}

// MARK: - Markdown (D-2 fallback)

/// The Markdown editor with the live-edit guard: `DocumentEditor` + the plain `NSTextView`.
@MainActor
final class MarkdownEditingBackend: DocumentEditingBackend {
    let editor: DocumentEditor
    let controller = EditorTextController()
    var onSendDrop: ((SendSource, SendDestination) -> Void)?
    var shouldWarnOnClose: Bool { false }

    init(session: Session, documentID: String, readOnlyReason: String? = nil) {
        editor = DocumentEditor(session: session, documentID: documentID)
        editor.readOnlyReason = readOnlyReason
    }

    var documentID: String { editor.documentID }
    var document: DocumentItem? { editor.document }
    var isLoaded: Bool { editor.isLoaded }
    var canEdit: Bool { editor.canEdit }
    var error: ILError? { editor.error }
    var markdown: String { editor.text }
    var plainText: String { editor.text }
    var versionsStamp: Int { editor.versionsStamp }
    var sizeWarning: String? { editor.sizeWarning }
    var readOnlyNotice: String? { editor.readOnlyReason }
    var conflict: DocumentEditor.Conflict? { editor.conflict }
    var isLive: Bool { false }
    var formatter: any DocumentFormatter { controller }

    var save: SaveIndicator {
        if let reason = editor.readOnlyReason { return SaveIndicator(title: "Read only", kind: .idle, reason: reason, canRetry: false) }
        switch editor.status {
        case .saving: return SaveIndicator(title: editor.status.title, kind: .saving, reason: nil, canRetry: false)
        case .notSaved(let reason):
            return SaveIndicator(title: editor.status.title, kind: .warning, reason: reason, canRetry: editor.conflict == nil)
        case .paused(let reason): return SaveIndicator(title: editor.status.title, kind: .warning, reason: reason, canRetry: false)
        default: return SaveIndicator(title: editor.status.title, kind: .idle, reason: nil, canRetry: false)
        }
    }

    func open() async { await editor.open() }
    func close() async { await editor.close() }
    func flush() async { await editor.flush() }
    func retry() async { await editor.retry() }
    func resolve(_ resolution: DocumentEditor.Resolution) async { await editor.resolve(resolution) }
    func updateMetadata(_ document: DocumentItem) { editor.updateMetadata(document) }
    func showComments(_ comments: [DocCommentItem], onClick: @escaping (String) -> Void) {}

    func editorView(writingMode: Bool) -> AnyView {
        AnyView(MarkdownTextView(text: Binding(get: { self.editor.text }, set: { self.editor.text = $0 }),
                                 isEditable: editor.canEdit, controller: controller))
    }
}

extension EditorTextController: DocumentFormatter {
    var selectedSource: String { selectedText }
    func isActive(_ action: MarkdownAction) -> Bool { false }
    var usesLinkSheet: Bool { false }
    var linkRequest: Int { 0 }
    func currentLink() -> String? { nil }
    func setLink(_ href: String?) {}
    func moveBlock(up: Bool) {}
    var sendSelectionRequest: Int { 0 }
    var pastedImage: PastedImage? { nil }
    func clearPastedImage() {}
}

/// Chooses and creates the backend for a document (D-22 with the schema check of spec 7.3 step 5).
@MainActor
enum DocumentBackendFactory {
    static func make(session: Session, documentID: String, openRoute: @escaping (AppRoute) -> Void) async -> any DocumentEditingBackend {
        #if IL_YRS
        let schema: String? = LiveEditingBackend.schemaVersion
        #else
        let schema: String? = nil
        #endif
        let server = try? await session.documents.document(documentID)
        // If the metadata didn't load, the Markdown editor shows the error with Retry.
        let mode = server == nil ? .markdown : DocumentEditingMode.choose(appSchemaVersion: schema, serverSchemaVersion: server?.schemaVersion)
        switch mode {
        case .live:
            #if IL_YRS
            return LiveEditingBackend(session: session, documentID: documentID, openRoute: openRoute)
            #else
            return MarkdownEditingBackend(session: session, documentID: documentID)
            #endif
        case .markdown:
            return MarkdownEditingBackend(session: session, documentID: documentID)
        case .markdownReadOnly(let reason):
            return MarkdownEditingBackend(session: session, documentID: documentID, readOnlyReason: reason)
        }
    }
}
