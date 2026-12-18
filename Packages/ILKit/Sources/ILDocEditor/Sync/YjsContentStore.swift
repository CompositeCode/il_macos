import Foundation
import ILCore
import ILDocModel

/// `DocumentContentStore` over the Yjs state, so the existing `DocumentEditor` (and anything
/// else that reads document content through that protocol) sees exactly what collaborators see,
/// embeds included, instead of the server's Markdown conversion.
///
/// Writes are the one thing it won't do: a Markdown `save` over a live Yjs document would replace
/// edits made at the same moment on the website (A-9), which is the reason for this path. Saving
/// the unchanged Markdown succeeds (it's a no-op); anything else throws `live_document`, and the
/// editor uses `YjsDocumentSync` instead. `PUT /content` stays for brand-new documents and
/// restores, as spec 7.3 says.
public struct YjsContentStore: DocumentContentStore {
    let api: DocumentSyncAPI

    public init(api: DocumentSyncAPI) { self.api = api }

    @MainActor public init(session: Session) {
        self.init(api: LiveDocumentSyncAPI(client: session.client, documents: session.documents))
    }

    public static let liveDocumentCode = "live_document"

    public func load(_ id: String) async throws -> DocumentSnapshot {
        async let metadata = api.document(id)
        async let state = api.state(id)
        let (document, (bytes, _)) = try await (metadata, state)
        let markdown = try Self.markdown(fromState: bytes)
        return DocumentSnapshot(document: document, markdown: markdown, version: document.version)
    }

    public func save(_ id: String, markdown: String, baseVersion: Int) async throws -> DocumentSnapshot {
        let current = try await load(id)
        if current.markdown == markdown { return current }
        throw ILError(kind: .api(status: 409, code: Self.liveDocumentCode),
                      message: "This document is edited live: changes are saved as you type, not as Markdown.")
    }

    /// The Markdown the reader and preview show, from a `/state` body.
    public static func markdown(fromState state: Data) throws -> String {
        let document = try YrsDocument(state: state)
        return MarkdownSerializer.markdown(try document.prosemirrorJSON())
    }
}
