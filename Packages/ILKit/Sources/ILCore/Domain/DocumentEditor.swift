import Foundation
import ILAPI
import Observation

/// Document content at one version.
public struct DocumentSnapshot: Sendable, Equatable {
    public var document: DocumentItem
    public var markdown: String
    public var version: Int

    public init(document: DocumentItem, markdown: String, version: Int) {
        self.document = document
        self.markdown = markdown
        self.version = version
    }
}

/// The editor's save path. `MarkdownContentStore` (`PUT /content` with `If-Match`, D-2) ships now;
/// the Yjs engine from spike S-1 can replace it without changing the editor (D-22).
public protocol DocumentContentStore: Sendable {
    func load(_ id: String) async throws -> DocumentSnapshot
    /// Writes `markdown` over `baseVersion`. A stale version throws `ILError` `version_conflict`.
    func save(_ id: String, markdown: String, baseVersion: Int) async throws -> DocumentSnapshot
}

/// Markdown writes: `PUT /v1/documents/{id}/content` with the document `version` ETag in `If-Match`.
public struct MarkdownContentStore: DocumentContentStore {
    let documents: DocumentService
    public init(documents: DocumentService) { self.documents = documents }

    public func load(_ id: String) async throws -> DocumentSnapshot {
        let document = try await documents.document(id)
        return DocumentSnapshot(document: document, markdown: document.markdown ?? "", version: document.version)
    }

    public func save(_ id: String, markdown: String, baseVersion: Int) async throws -> DocumentSnapshot {
        let document = try await documents.saveContent(id, markdown: markdown, ifMatch: "W/\"\(baseVersion)\"")
        return DocumentSnapshot(document: document, markdown: document.markdown ?? markdown, version: document.version)
    }
}

/// Which editor a document window uses (spec 7.3, decisions.md D-22).
public enum DocumentEditingMode: Equatable, Sendable {
    /// Live co-editing through Yjs (`ILDocEditor`).
    case live
    /// The Markdown editor with the live-edit guard (D-2): this build has no Yjs engine.
    case markdown
    /// The server's `schema_version` isn't the one this build implements: show the document,
    /// read-only, without Markdown writes that could drop what the app doesn't understand.
    case markdownReadOnly(String)

    public static let newerSchemaMessage = "This document uses newer formatting — update the app to edit it."

    /// - Parameters:
    ///   - appSchemaVersion: the schema this build edits through Yjs; `nil` when the Yjs engine
    ///     isn't built in (a clone without the yrs library).
    ///   - serverSchemaVersion: `schema_version` from `GET /v1/documents/{id}`.
    public static func choose(appSchemaVersion: String?, serverSchemaVersion: String?) -> DocumentEditingMode {
        guard let appSchemaVersion else { return .markdown }
        if let serverSchemaVersion, serverSchemaVersion != appSchemaVersion { return .markdownReadOnly(newerSchemaMessage) }
        return .live
    }
}

/// One open document: its text, autosave and the live-edit guard (SPECIFICATION.md 7.3).
@MainActor
@Observable
public final class DocumentEditor {
    public enum SaveStatus: Equatable, Sendable {
        case saved
        /// Edited, waiting for the autosave debounce.
        case edited
        case saving
        /// With a reason; **Retry** saves again.
        case notSaved(String)
        /// Someone else edited live; autosave waits until their changes are merged.
        case paused(String)

        public var title: String {
            switch self {
            case .saved: "Saved"
            case .edited: "Edited"
            case .saving: "Saving…"
            case .notSaved: "Not saved"
            case .paused: "Paused"
            }
        }
    }

    /// Two versions to merge (the merge sheet: Keep mine / Take theirs / Merge manually).
    public struct Conflict: Equatable, Sendable {
        public enum Reason: Sendable { case versionConflict, liveEdit }
        public var mine: String
        public var theirs: String
        public var theirsVersion: Int
        public var reason: Reason

        public var message: String {
            switch reason {
            case .versionConflict: "This document was changed somewhere else since you opened it."
            case .liveEdit: "Someone else is editing this document on the web right now."
            }
        }

        /// Both versions in one buffer, for **Merge manually**.
        public var mergeDraft: String {
            "<<<<<<< Your version\n\(mine)\n=======\n\(theirs)\n>>>>>>> Their version\n"
        }
    }

    public enum Resolution: Sendable, Equatable {
        case keepMine, takeTheirs
        case merged(String)
    }

    public let documentID: String
    public private(set) var document: DocumentItem?
    public var text: String = "" {
        didSet { if text != oldValue { textDidChange() } }
    }
    /// The content last loaded or saved.
    public private(set) var savedText = ""
    /// The content version the next write is based on (`If-Match`).
    public private(set) var version = 0
    public private(set) var status: SaveStatus = .saved
    public var conflict: Conflict?
    public private(set) var isLoaded = false
    public var error: ILError?
    /// Bumped by `doc.version_created`, so the Versions pane refreshes live.
    public private(set) var versionsStamp = 0

    @ObservationIgnored private let session: Session
    @ObservationIgnored private let store: any DocumentContentStore
    @ObservationIgnored private let autosaveDelay: Duration
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var listener: UUID?
    @ObservationIgnored private var isSaving = false
    @ObservationIgnored private var liveEditPending = false

    public init(session: Session, documentID: String, store: (any DocumentContentStore)? = nil, autosaveDelay: Duration = .seconds(1)) {
        self.session = session
        self.documentID = documentID
        self.store = store ?? MarkdownContentStore(documents: session.documents)
        self.autosaveDelay = autosaveDelay
    }

    /// Set to open the document read-only with this reason (a newer `schema_version`).
    public var readOnlyReason: String?

    public var isDirty: Bool { text != savedText }
    public var canEdit: Bool { readOnlyReason == nil && (document?.canEdit ?? false) }
    public var channel: String { "doc/\(documentID)" }

    /// Warns at 90 % of the 2 MB limit, and refuses to save above it.
    public var sizeWarning: String? {
        let bytes = text.utf8.count
        if bytes > DocumentService.maxBytes { return "This document is over the 2 MB limit and can't be saved. Shorten it to keep editing." }
        if bytes >= DocumentService.maxBytes * 9 / 10 { return "This document is close to the 2 MB limit." }
        return nil
    }

    // MARK: Lifecycle

    public func open() async {
        if listener == nil {
            listener = session.hub.listen("doc.") { [weak self] event in self?.receive(event) }
            session.requestChannels([channel], for: "doc-\(documentID)")
        }
        do {
            let snapshot = try await store.load(documentID)
            document = snapshot.document
            savedText = snapshot.markdown
            version = snapshot.version
            text = snapshot.markdown
            status = .saved
            isLoaded = true
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Flushes unsaved text and stops listening (window close, app quit, sleep).
    public func close() async {
        await flush()
        if let listener { session.hub.stopListening(listener) }
        listener = nil
        session.releaseChannels(for: "doc-\(documentID)")
    }

    /// Keeps metadata changes (rename, move, visibility, publish) without touching the content version.
    public func updateMetadata(_ updated: DocumentItem) {
        var copy = updated
        copy.markdown = nil
        document = copy
    }

    // MARK: Autosave

    private func textDidChange() {
        guard isLoaded, isDirty else { return }
        if case .paused = status { return }
        if conflict == nil, !isSaving { status = .edited }
        scheduleSave()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let delay = autosaveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    /// Saves now if there is anything to save.
    public func flush() async {
        pendingSave?.cancel()
        pendingSave = nil
        await save()
    }

    public func retry() async {
        error = nil
        await save()
    }

    public func save() async {
        guard isLoaded, canEdit, conflict == nil, !liveEditPending, isDirty else { return }
        if case .paused = status { return }
        guard !isSaving else { return }
        if text.utf8.count > DocumentService.maxBytes {
            status = .notSaved("Over the 2 MB limit")
            return
        }
        isSaving = true
        status = .saving
        let sent = text
        do {
            let snapshot = try await store.save(documentID, markdown: sent, baseVersion: version)
            savedText = sent
            version = snapshot.version
            updateMetadata(snapshot.document)
            error = nil
            status = isDirty ? .edited : .saved
        } catch {
            let failure = ILError.from(error)
            if failure.isVersionConflict || failure.code == "precondition_required" {
                isSaving = false
                await enterConflict(.versionConflict)
                return
            }
            self.error = failure
            status = .notSaved(failure.message)
        }
        isSaving = false
        if isDirty, status == .edited { scheduleSave() }
    }

    private func enterConflict(_ reason: Conflict.Reason) async {
        pendingSave?.cancel()
        do {
            let latest = try await store.load(documentID)
            updateMetadata(latest.document)
            conflict = Conflict(mine: text, theirs: latest.markdown, theirsVersion: latest.version, reason: reason)
            status = .notSaved(reason == .versionConflict ? "Changed elsewhere" : "Edited live elsewhere")
        } catch {
            self.error = ILError.from(error)
            status = .notSaved(ILError.from(error).message)
        }
    }

    /// Applies the merge sheet's choice and resumes autosave.
    public func resolve(_ resolution: Resolution) async {
        guard let conflict else { return }
        savedText = conflict.theirs
        version = conflict.theirsVersion
        self.conflict = nil
        liveEditPending = false
        switch resolution {
        case .keepMine:
            status = .edited
            text = conflict.mine
        case .takeTheirs:
            text = conflict.theirs
            status = .saved
        case .merged(let merged):
            status = .edited
            text = merged
        }
        await save()
        if !isDirty { status = .saved }
    }

    // MARK: Live-edit guard

    private func receive(_ event: RealtimeEvent) {
        guard event.channel == channel || event.channel == "doc/\(documentID)/*" else { return }
        switch event.type {
        case "doc.update":
            // Our own writes echo back with our id; `null` is a server-side rewrite (for example Send to…).
            let actor = event.data?["actor"]?.stringValue
            guard actor != session.me.id else { return }
            Task { await liveEditDetected() }
        case "doc.version_created":
            versionsStamp += 1
        default:
            break
        }
    }

    /// Stops autosaving, re-reads, and either takes the new text or asks how to merge (D-2 guard).
    func liveEditDetected() async {
        guard isLoaded, !liveEditPending, conflict == nil else { return }
        liveEditPending = true
        pendingSave?.cancel()
        status = .paused("Someone else is editing")
        while isSaving { try? await Task.sleep(for: .milliseconds(20)) }
        do {
            let latest = try await store.load(documentID)
            updateMetadata(latest.document)
            if isDirty {
                conflict = Conflict(mine: text, theirs: latest.markdown, theirsVersion: latest.version, reason: .liveEdit)
                status = .notSaved("Edited live elsewhere")
            } else {
                savedText = latest.markdown
                version = latest.version
                text = latest.markdown
                liveEditPending = false
                status = .saved
            }
        } catch {
            self.error = ILError.from(error)
            liveEditPending = false
            status = .notSaved(ILError.from(error).message)
        }
    }
}
