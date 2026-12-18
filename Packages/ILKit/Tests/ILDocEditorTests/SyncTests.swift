import AppKit
import Foundation
import ILCore
import ILMock
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// The collaborative save path against the mock API (real generated client and middlewares):
/// `/state`, batched `/updates`, `doc.update` events, gaps, reconnects, read-only.
@MainActor
struct SyncTests {
    let mock = MockInterlinedList()

    func session(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    func welcomeID() throws -> String { try #require(mock.documentID(titled: "Welcome to Documents")) }

    /// The server's tree right now.
    func serverTree(_ id: String) throws -> PMNode {
        try YrsDocument(state: try #require(mock.yjsState(documentID: id))).prosemirrorJSON()
    }

    /// Someone on the website makes an edit to the server's current state.
    func webEdit(_ id: String, deliver: Bool = true, _ edit: (YrsDocument) throws -> Data?) throws {
        let web = try YrsDocument(state: try #require(mock.yjsState(documentID: id)), clientID: 2)
        let update = try #require(try edit(web))
        #expect(mock.simulateYjsUpdate(documentID: id, byHandle: "grace", update: update, deliver: deliver))
    }

    func settle() async { for _ in 0..<5 { await Task.yield() } ; try? await Task.sleep(for: .milliseconds(30)) }

    @Test func openLoadsStateAndTypingIsPostedAsOneBatch() async throws {
        let s = try await session()
        let id = try welcomeID()
        let sync = YjsDocumentSync(session: s, documentID: id, clientID: 30, batchInterval: .milliseconds(40))
        let document = try await sync.open()
        #expect(sync.status == .saved)
        #expect(!document.isReadOnly)
        let bridge = try DocumentModelBridge(document: document)
        #expect(bridge.tree.children.first == h(1, "Welcome"))
        #expect(bridge.tree.children.contains { $0.type == "taskList" })
        #expect(bridge.tree.children.contains { $0.type == "ilEmbed" }, "embeds come through /state, not a Markdown conversion")

        bridge.select(NSRange(location: 7, length: 0))
        for word in [" to", " the", " Mac"] {
            bridge.textView.insertText(word, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        bridge.textView.insertNewline(nil)
        #expect(sync.status == .saving)
        #expect(await eventually { sync.status == .saved })
        await settle()
        #expect(mock.postedYjsUpdates(documentID: id).count == 1, "four edits within the batch interval are one POST")
        #expect(try serverTree(id) == bridge.tree)
        #expect(sync.watermark > 0)
        // The server's Markdown (GET /documents/{id}) follows the live document.
        let markdown = try await s.documents.document(id).markdown ?? ""
        #expect(markdown.hasPrefix("# Welcome to the Mac"))
    }

    @Test func remoteUpdatesApplyAndGapsReloadState() async throws {
        let s = try await session()
        let id = try welcomeID()
        let sync = YjsDocumentSync(session: s, documentID: id, clientID: 30)
        let document = try await sync.open()
        let bridge = try DocumentModelBridge(document: document)
        await settle()

        try webEdit(id) { try $0.insertText("Hello ", at: TextPosition(block: [1], offset: 0), marks: []) }
        await settle()
        #expect(bridge.tree.children[1].textContent.hasPrefix("Hello Documents"))
        #expect(sync.reloads == 0)
        let mark = sync.watermark

        // One event is lost; the next shows prev_watermark ahead of ours → /state is reloaded.
        try webEdit(id, deliver: false) { try $0.insertText("[lost] ", at: TextPosition(block: [1], offset: 0), marks: []) }
        try webEdit(id) { try $0.insertText("[next] ", at: TextPosition(block: [1], offset: 0), marks: []) }
        await settle()
        #expect(sync.reloads == 1)
        #expect(sync.watermark > mark)
        #expect(bridge.tree == (try serverTree(id)))
        #expect(bridge.consistencyProblem() == nil)
    }

    @Test func reconnectCatchesUpAndResendsWhatTheServerLacks() async throws {
        let s = try await session()
        let id = try welcomeID()
        let api = FlakyAPI(base: LiveDocumentSyncAPI(client: s.client, documents: s.documents))
        let sync = YjsDocumentSync(documentID: id, api: api, hub: s.hub, myUserID: s.me.id,
                                   requestChannels: { s.requestChannels($0, for: "test") }, clientID: 30,
                                   batchInterval: .milliseconds(20))
        let document = try await sync.open()
        let bridge = try DocumentModelBridge(document: document)
        await settle()

        // Offline: the post fails, the edit is kept and the status says so.
        api.failNextPosts = 1
        bridge.select(NSRange(location: 0, length: 0))
        bridge.textView.insertText("Offline ", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = await eventually { if case .notSaved = sync.status { true } else { false } }
        await settle()
        if case .offline = sync.status {} else { Issue.record("expected Not yet saved, got \(sync.status)") }
        #expect(sync.status.title == "Not yet saved" && sync.shouldWarnOnClose)
        #expect(sync.hasUnsentChanges)

        // Meanwhile the website edits and we miss the event.
        try webEdit(id, deliver: false) { try $0.insertText(" (web)", at: TextPosition(block: [1], offset: 9), marks: []) }

        // Reconnect: realtime.connected → /state reload, then our unsent edit goes up (retry).
        mock.emitDocumentEvent(channel: "", type: "realtime.connected", data: [:])
        _ = await eventually { sync.reloads >= 1 && sync.status == .saved && !sync.hasUnsentChanges }
        await settle()
        #expect(sync.reloads >= 1)
        #expect(sync.status == .saved)
        #expect(!sync.hasUnsentChanges)
        let server = try serverTree(id)
        #expect(server == bridge.tree)
        #expect(server.children[0].textContent == "Offline Welcome")
        #expect(server.children[1].textContent.contains("(web)"))
    }

    @Test func aWriteTheServerLostIsResentAfterTheNextReload() async throws {
        let s = try await session()
        let id = try welcomeID()
        let api = FlakyAPI(base: LiveDocumentSyncAPI(client: s.client, documents: s.documents))
        let sync = YjsDocumentSync(documentID: id, api: api, hub: s.hub, myUserID: s.me.id, clientID: 30,
                                   batchInterval: .milliseconds(20))
        let document = try await sync.open()
        let bridge = try DocumentModelBridge(document: document)
        api.dropNextPosts = 1 // acknowledged but not stored (the 5xx-after-publish case)
        bridge.select(NSRange(location: 0, length: 0))
        bridge.textView.insertText("Kept ", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await eventually { !sync.hasUnsentChanges })
        #expect(try serverTree(id).children[0].textContent == "Welcome")
        await sync.catchUp()
        #expect(try serverTree(id).children[0].textContent == "Kept Welcome")
    }

    @Test func largeBatchesAreSentAsTheirIndividualUpdates() async throws {
        let s = try await session()
        let id = try welcomeID()
        let sync = YjsDocumentSync(documentID: id, api: LiveDocumentSyncAPI(client: s.client, documents: s.documents),
                                   hub: s.hub, myUserID: s.me.id, clientID: 30, batchInterval: .seconds(60),
                                   maxUpdateBytes: 60)
        let document = try await sync.open()
        let bridge = try DocumentModelBridge(document: document)
        bridge.select(NSRange(location: 0, length: 0))
        for word in ["one is a fairly long word ", "two is a fairly long word ", "three is a long word ", "four is a long word "] {
            bridge.textView.insertText(word, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        await sync.flush()
        #expect(mock.postedYjsUpdates(documentID: id).count == 4)
        #expect(try serverTree(id) == bridge.tree)
    }

    @Test func aNewerSchemaOpensReadOnly() async throws {
        let s = try await session()
        let id = try welcomeID()
        mock.setSchemaVersion("ffffffffffffffff", documentID: id)
        let sync = YjsDocumentSync(session: s, documentID: id)
        let document = try await sync.open()
        #expect(document.isReadOnly)
        #expect(sync.status == .readOnly(YjsDocumentSync.newerSchemaMessage))
        let bridge = try DocumentModelBridge(document: document)
        let before = bridge.tree
        bridge.select(NSRange(location: 0, length: 0))
        bridge.textView.insertText("nope", replacementRange: NSRange(location: NSNotFound, length: 0))
        bridge.insertNewline()
        #expect(bridge.tree == before)
        #expect(!bridge.textView.isEditable)
        await sync.flush()
        #expect(mock.postedYjsUpdates(documentID: id).isEmpty)
        // Remote edits still show (read-only isn't frozen).
        try webEdit(id) { try $0.insertText("Live ", at: TextPosition(block: [0], offset: 0), marks: []) }
        await settle()
        #expect(bridge.tree.children[0].textContent == "Live Welcome")
    }

    @Test func contentStoreReadsYjsAndRefusesMarkdownOverwrites() async throws {
        let s = try await session()
        let id = try welcomeID()
        let store = YjsContentStore(session: s)
        let snapshot = try await store.load(id)
        #expect(snapshot.markdown.contains("[Debugging tip](https://interlinedlist.com/@grace/m/m_1 \"il-embed\")"))
        #expect(snapshot.markdown.contains("- [x] Open this document"))
        // The existing editor works unchanged on top of it (read path).
        let editor = DocumentEditor(session: s, documentID: id, store: store)
        await editor.open()
        #expect(editor.text == snapshot.markdown)
        _ = try await store.save(id, markdown: snapshot.markdown, baseVersion: snapshot.version) // no-op
        await #expect(throws: ILError.self) {
            _ = try await store.save(id, markdown: snapshot.markdown + "\nmore", baseVersion: snapshot.version)
        }
    }

    @Test func awarenessIsPublishedThrottledAndRemoteCursorsResolve() async throws {
        let s = try await session()
        let id = try welcomeID()
        let editor = CollaborativeDocumentEditor(session: s, documentID: id)
        await editor.open()
        let bridge = try #require(editor.bridge)
        let awareness = try #require(editor.awareness)
        await settle()
        #expect(mock.realtime.published.contains { $0.channel == "doc/\(id)/awareness" && $0.type == "awareness" })
        let initial = awareness.publishCount
        for i in 0..<10 { bridge.select(NSRange(location: i, length: 0)) } // ten moves in a burst
        await settle()
        #expect(awareness.publishCount - initial <= 1, "at most one publish per second; the rest is one trailing publish")

        // A collaborator (website) with a selection over "Welcome".
        let document = try #require(editor.sync.document)
        let anchor = try document.yrs.anchorJSON(for: TextPosition(block: [0], offset: 0))
        let head = try document.yrs.anchorJSON(for: TextPosition(block: [0], offset: 7))
        let state = "{\"cursor\":{\"anchor\":\(anchor),\"head\":\(head)},\"user\":{\"color\":\"#30a46c\",\"name\":\"Grace\"}}"
        let update = AwarenessCodec.encode([.init(clientID: 99, clock: 1, stateJSON: state)])
        mock.emitDocumentEvent(channel: "doc/\(id)/awareness", type: "awareness",
                               data: ["update": .string(update.base64EncodedString()), "client": 99])
        await settle()
        #expect(awareness.peers[99]?.name == "Grace")
        #expect(editor.remoteCursors == [RemoteCursor(id: 99, name: "Grace", color: "#30a46c", anchor: 0, head: 7)])
        // Their cursor follows text inserted before it.
        bridge.select(NSRange(location: 0, length: 0))
        bridge.textView.insertText(">> ", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        #expect(editor.remoteCursors.first?.head == 10)
        // Leaving removes them.
        let gone = AwarenessCodec.encode([.init(clientID: 99, clock: 2, stateJSON: nil)])
        mock.emitDocumentEvent(channel: "doc/\(id)/awareness", type: "awareness",
                               data: ["update": .string(gone.base64EncodedString()), "client": 99])
        await settle()
        #expect(awareness.peers.isEmpty)
        #expect(editor.remoteCursors.isEmpty)
        await editor.close()
    }

    @Test func awarenessCodecMatchesYProtocols() throws {
        // y-protocols encodeAwarenessUpdate for client 5, clock 2, state {"a":1}.
        let entries = [AwarenessCodec.Entry(clientID: 5, clock: 2, stateJSON: "{\"a\":1}")]
        let data = AwarenessCodec.encode(entries)
        #expect([UInt8](data) == [1, 5, 2, 7] + Array("{\"a\":1}".utf8))
        #expect(try AwarenessCodec.decode(data) == entries)
        // Large client ids use lib0 varUint (7 bits per byte).
        let big = AwarenessCodec.Entry(clientID: 3_000_000_000, clock: 300, stateJSON: nil)
        #expect(try AwarenessCodec.decode(AwarenessCodec.encode([big])) == [big])
    }
}

/// Wraps the real API to fail or drop posts on purpose.
final class FlakyAPI: DocumentSyncAPI, @unchecked Sendable {
    let base: DocumentSyncAPI
    private let lock = NSLock()
    private var _fail = 0, _drop = 0
    var failNextPosts: Int { get { lock.withLock { _fail } } set { lock.withLock { _fail = newValue } } }
    var dropNextPosts: Int { get { lock.withLock { _drop } } set { lock.withLock { _drop = newValue } } }

    init(base: DocumentSyncAPI) { self.base = base }

    func document(_ id: String) async throws -> DocumentItem { try await base.document(id) }
    func state(_ id: String) async throws -> (state: Data, watermark: Int) { try await base.state(id) }

    func postUpdate(_ id: String, _ update: Data) async throws -> (watermark: Int, previous: Int) {
        let (fail, drop): (Bool, Bool) = lock.withLock {
            if _fail > 0 { _fail -= 1; return (true, false) }
            if _drop > 0 { _drop -= 1; return (false, true) }
            return (false, false)
        }
        if fail { throw ILError(kind: .offline, message: "You're offline.") }
        if drop { return (watermark: 0, previous: 0) }
        return try await base.postUpdate(id, update)
    }
}
