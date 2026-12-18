import Foundation
import ILCore
import ILDocModel
import Observation
import OSLog

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor.Sync")

/// The collaborative save path for one open document (spec 7.3 steps 1–3 and 5):
///
/// 1. **Open:** metadata (`schema_version`, `my_role`) and `/state` into a yrs document.
/// 2. **Local edits:** batched for `batchInterval` (250 ms) and posted as one v1 update made with
///    `encodeStateAsUpdate(since:)` from the last acknowledged clock (yffi has no `mergeUpdates`);
///    a batch over 256 KB is posted as its individual updates. Failed posts are retried with
///    backoff; the next batch simply includes them (offline editing keeps working).
/// 3. **Others' edits:** `doc.update` events are applied (with selection preservation). A
///    `prev_watermark` ahead of ours means we missed one: reload `/state`. After every reconnect,
///    reload `/state` and re-send whatever the server lacks.
/// 5. **Schema:** a different `schema_version` opens the document read-only.
@MainActor
@Observable
public final class YjsDocumentSync {
    public enum Status: Equatable, Sendable {
        case loading
        case saved
        case saving
        /// A server error: edits are kept and retried.
        case notSaved(String)
        /// Offline: edits are kept on this Mac (the outbox) and sent when the connection is back.
        case offline(String)
        case readOnly(String)

        public var title: String {
            switch self {
            case .loading: "Opening…"
            case .saved: "Saved"
            case .saving: "Saving…"
            case .notSaved: "Not saved"
            case .offline: "Not yet saved"
            case .readOnly: "Read only"
            }
        }
    }

    public static let offlineMessage = "You're offline. Your changes are kept on this Mac and will be saved when you're back online."

    public static let newerSchemaMessage = "This document uses newer formatting — update the app to edit it."

    public let documentID: String
    public private(set) var status: Status = .loading
    public private(set) var metadata: DocumentItem?
    public private(set) var watermark = 0
    @ObservationIgnored public private(set) var document: EditorDocument?
    /// Number of `/state` reloads (gaps, reconnects), for diagnostics and tests.
    public private(set) var reloads = 0

    @ObservationIgnored private let api: DocumentSyncAPI
    @ObservationIgnored private let hub: RealtimeHub?
    @ObservationIgnored private let myUserID: String?
    @ObservationIgnored private let channels: ((Set<String>) -> Void)?
    @ObservationIgnored private let clientID: UInt64?
    @ObservationIgnored private let batchInterval: Duration
    @ObservationIgnored private let schemaVersion: String
    @ObservationIgnored let maxUpdateBytes: Int
    @ObservationIgnored private var listener: UUID?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var isCatchingUp = false
    @ObservationIgnored private var retryDelay: Duration = .milliseconds(500)
    /// Our client's clock the server has acknowledged; everything after it is unsent.
    @ObservationIgnored private var ackedClock: UInt64 = 0
    /// Local updates since `ackedClock` (mirrored in the outbox; posted one by one only when a
    /// merged batch is too large).
    @ObservationIgnored private var pending: [OutboxEntry] = []
    /// Our clock after the last local update (the next entry's start).
    @ObservationIgnored private var lastLocalClock: UInt64 = 0
    /// Clients of earlier sessions whose unsent updates were replayed from the outbox, with the
    /// server's clock for them: the next post includes everything after it.
    @ObservationIgnored private var replayFloors: [UInt64: UInt64] = [:]
    @ObservationIgnored private let outbox: DocumentOutboxStorage?
    /// Updates replayed from the outbox when the document opened (diagnostics, tests).
    public private(set) var replayedCount = 0
    /// Awareness events go here (set by `DocumentAwareness`).
    @ObservationIgnored var onAwareness: ((RealtimeEvent) -> Void)?

    public init(documentID: String, api: DocumentSyncAPI, hub: RealtimeHub?, myUserID: String?,
                requestChannels: ((Set<String>) -> Void)? = nil, clientID: UInt64? = nil,
                batchInterval: Duration = .milliseconds(250), maxUpdateBytes: Int = 256 * 1024,
                schemaVersion: String = DocSchema.version, outbox: DocumentOutboxStorage? = nil) {
        self.outbox = outbox
        self.documentID = documentID
        self.api = api
        self.hub = hub
        self.myUserID = myUserID
        self.channels = requestChannels
        self.clientID = clientID
        self.batchInterval = batchInterval
        self.maxUpdateBytes = maxUpdateBytes
        self.schemaVersion = schemaVersion
    }

    /// Wires to a signed-in session: its API client, realtime hub and channel requests.
    public convenience init(session: Session, documentID: String, clientID: UInt64? = nil,
                            batchInterval: Duration = .milliseconds(250), outbox: DocumentOutboxStorage? = nil) {
        self.init(documentID: documentID, api: LiveDocumentSyncAPI(client: session.client, documents: session.documents),
                  hub: session.hub, myUserID: session.me.id,
                  requestChannels: { [weak session] channels in session?.requestChannels(channels, for: "yjs-\(documentID)") },
                  clientID: clientID, batchInterval: batchInterval, outbox: outbox)
    }

    public var channel: String { "doc/\(documentID)" }
    public var awarenessChannel: String { "doc/\(documentID)/awareness" }
    public var isReadOnly: Bool { document?.isReadOnly ?? true }
    public var hasUnsentChanges: Bool {
        !pending.isEmpty || !replayFloors.isEmpty || (document.map { myClock(in: $0) > ackedClock } ?? false)
    }
    /// Local updates not yet acknowledged (also stored in the outbox).
    public var unsentCount: Int { pending.count }
    public var isOffline: Bool { if case .offline = status { return true } else { return false } }
    /// Closing now would leave changes only on this Mac: warn (spec 7.3, offline).
    public var shouldWarnOnClose: Bool { hasUnsentChanges && isOffline }

    // MARK: Open / close

    /// Loads metadata and `/state` and starts listening. Throws on load failure.
    @discardableResult
    public func open() async throws -> EditorDocument {
        if let document { return document }
        if listener == nil, let hub {
            listener = hub.listen("") { [weak self] event in self?.receive(event) }
            channels?([channel])
        }
        let meta = try await api.document(documentID)
        metadata = meta
        let (state, mark) = try await api.state(documentID)
        let yrs = try YrsDocument(state: state, clientID: clientID)
        let editor = EditorDocument(yrs: yrs)
        watermark = mark
        ackedClock = myClock(in: editor)
        let serverSchema = meta.schemaVersion
        if let serverSchema, serverSchema != schemaVersion {
            editor.isReadOnly = true
            status = .readOnly(Self.newerSchemaMessage)
        } else if !meta.canEdit {
            editor.isReadOnly = true
            status = .readOnly("You can view this document but not edit it.")
        } else {
            status = .saved
        }
        if !editor.isReadOnly { replayOutbox(into: editor) }
        lastLocalClock = myClock(in: editor)
        editor.onLocalUpdate = { [weak self] update in self?.enqueue(update) }
        document = editor
        if !pending.isEmpty {
            status = .saving
            scheduleFlush(after: .zero)
        }
        return editor
    }

    private var outboxKey: (account: String, document: String)? {
        guard outbox != nil, let myUserID else { return nil }
        return (myUserID, documentID)
    }

    /// Applies what an earlier session couldn't send (quit or crash while offline), skipping what
    /// the server's state already has, and queues it for the first post.
    private func replayOutbox(into editor: EditorDocument) {
        guard let outbox, let key = outboxKey else { return }
        let stored = outbox.load(account: key.account, document: key.document)
        guard !stored.isEmpty else { return }
        let serverVector = (try? Lib0.decodeStateVector(editor.yrs.stateVector())) ?? [:]
        var unknown: [OutboxEntry] = []
        for entry in stored where !entry.isKnown(to: serverVector) {
            do {
                try editor.yrs.apply(update: entry.update)
                unknown.append(entry)
            } catch {
                logger.error("An outbox update didn't apply: \(error.localizedDescription, privacy: .public)")
            }
        }
        for entry in unknown where entry.client != editor.yrs.clientID {
            replayFloors[entry.client] = min(replayFloors[entry.client] ?? .max, serverVector[entry.client] ?? 0)
        }
        pending = unknown
        replayedCount = unknown.count
        outbox.replace(with: unknown, account: key.account, document: key.document)
        if !unknown.isEmpty { logger.info("Replayed \(unknown.count) unsent updates for \(self.documentID, privacy: .public)") }
    }

    /// Sends what's unsent and stops listening (window close, quit, sleep).
    public func close() async {
        flushTask?.cancel()
        await flush()
        if let listener { hub?.stopListening(listener) }
        listener = nil
        channels?([])
    }

    // MARK: Sending

    private func enqueue(_ update: Data) {
        guard let document, !document.isReadOnly else { return }
        let end = myClock(in: document)
        let entry = OutboxEntry(client: document.yrs.clientID, start: lastLocalClock, end: max(end, lastLocalClock), update: update)
        lastLocalClock = max(end, lastLocalClock)
        pending.append(entry)
        if let key = outboxKey { outbox?.append(entry, account: key.account, document: key.document) }
        if status == .saved { status = .saving }
        scheduleFlush(after: batchInterval)
    }

    private func scheduleFlush(after delay: Duration) {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            await self.flush()
        }
    }

    private func myClock(in document: EditorDocument) -> UInt64 {
        let vector = (try? Lib0.decodeStateVector(document.yrs.stateVector())) ?? [:]
        return vector[document.yrs.clientID] ?? 0
    }

    /// The update holding our changes after `ackedClock` (and the delete set).
    func unsentUpdate() throws -> Data? {
        guard let document else { return nil }
        var vector = try Lib0.decodeStateVector(document.yrs.stateVector())
        let me = document.yrs.clientID
        let now = vector[me] ?? 0
        let hasDeletesOnly = !pending.isEmpty
        guard now > ackedClock || hasDeletesOnly || !replayFloors.isEmpty else { return nil }
        vector[me] = ackedClock
        if ackedClock == 0 { vector[me] = nil }
        // Updates replayed from an earlier session's outbox, under that session's client.
        for (client, floor) in replayFloors { vector[client] = floor == 0 ? nil : floor }
        return try document.yrs.encodeStateAsUpdate(since: Lib0.encodeStateVector(vector))
    }

    private func saveOutbox() {
        if let key = outboxKey { outbox?.replace(with: pending, account: key.account, document: key.document) }
    }

    /// Posts everything unsent now. Safe to call at any time.
    public func flush() async {
        guard let document, !document.isReadOnly, !isSending else { return }
        guard let body = try? unsentUpdate() else {
            if !pending.isEmpty { pending = []; saveOutbox() }
            if status == .saving { status = .saved }
            return
        }
        isSending = true
        defer { isSending = false }
        status = .saving
        let clockAtSend = myClock(in: document)
        let sentCount = pending.count
        do {
            if body.count <= maxUpdateBytes {
                acknowledge(try await api.postUpdate(documentID, body))
            } else {
                // Too large merged: send the individual updates (each one is a keystroke or a command).
                for entry in pending.prefix(sentCount) {
                    guard entry.update.count <= maxUpdateBytes else {
                        throw ILError(kind: .api(status: 413, code: "payload_too_large"), message: "This change is too large to save. Undo it and paste in smaller parts.")
                    }
                    acknowledge(try await api.postUpdate(documentID, entry.update))
                }
            }
            ackedClock = max(ackedClock, clockAtSend)
            pending.removeFirst(min(sentCount, pending.count))
            replayFloors = [:]
            saveOutbox()
            retryDelay = .milliseconds(500)
            status = hasUnsentChanges ? .saving : .saved
            if hasUnsentChanges { scheduleFlush(after: batchInterval) }
        } catch {
            let failure = ILError.from(error)
            logger.error("Posting updates failed: \(failure.message, privacy: .public)")
            if failure.status == 403 {
                document.isReadOnly = true
                status = .readOnly(failure.message)
                return
            }
            status = failure.kind == .offline ? .offline(Self.offlineMessage) : .notSaved(failure.message)
            if failure.status != 413 && failure.status != 422 {
                let delay = retryDelay
                retryDelay = min(retryDelay * 2, .seconds(30))
                scheduleFlush(after: delay)
            }
        }
    }

    private func acknowledge(_ ack: (watermark: Int, previous: Int)) {
        // Only advance if nothing landed in between; otherwise that update's event will advance it.
        if ack.previous == watermark { watermark = ack.watermark }
    }

    // MARK: Receiving

    func receive(_ event: RealtimeEvent) {
        // AppSync delivers sub-channel events under the subscription's name (`doc/{id}` for `doc/{id}/*`).
        if event.type == "awareness", event.channel == awarenessChannel || event.channel == channel {
            onAwareness?(event)
            return
        }
        if event.type == "realtime.connected" {
            if document != nil { Task { await catchUp() } }
            return
        }
        guard event.type == "doc.update", event.channel == channel || event.channel == "\(channel)/*" else { return }
        guard let document, let data = event.data,
              let base64 = data["update"]?.stringValue, let update = Data(base64Encoded: base64) else { return }
        let previous = Int(data["prev_watermark"]?.stringValue ?? "") ?? 0
        let mark = Int(data["watermark"]?.stringValue ?? "") ?? 0
        if previous > watermark {
            // We missed at least one update: the server's state has it.
            Task { await catchUp() }
            return
        }
        do {
            try document.performRemoteChange { try document.yrs.apply(update: update) }
            if previous == watermark { watermark = max(watermark, mark) }
        } catch {
            logger.error("A doc.update didn't apply: \(error.localizedDescription, privacy: .public)")
            Task { await catchUp() }
        }
    }

    /// Reloads `/state` (gap or reconnect), merges it, and re-sends anything the server lacks.
    public func catchUp() async {
        guard let document, !isCatchingUp else { return }
        isCatchingUp = true
        defer { isCatchingUp = false }
        do {
            let (state, mark) = try await api.state(documentID)
            let server = try YrsDocument(state: state)
            try document.performRemoteChange { try document.yrs.apply(update: state) }
            watermark = max(watermark, mark)
            reloads += 1
            let serverVector = try Lib0.decodeStateVector(server.stateVector())
            let serverHas = serverVector[document.yrs.clientID] ?? 0
            if serverHas < ackedClock {
                // Something we thought was stored isn't (a write failed after its event went out).
                ackedClock = serverHas
            }
            if hasUnsentChanges { await flush() }
        } catch {
            logger.error("Catch-up failed: \(error.localizedDescription, privacy: .public)")
            let failure = ILError.from(error)
            status = failure.kind == .offline ? .offline(Self.offlineMessage) : .notSaved(failure.message)
        }
    }
}
