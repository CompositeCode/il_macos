import AppKit
import Foundation
import ILCore
import ILMock
import Testing
@testable import ILDocEditor
@testable import ILDocModel

/// Keeps what was appended, so a test can put acknowledged entries back (a crash after the
/// server acknowledged a post but before the outbox was rewritten).
@MainActor
final class RecordingOutboxStorage: DocumentOutboxStorage {
    let inner = InMemoryOutboxStorage()
    private(set) var appended: [OutboxEntry] = []
    func load(account: String, document: String) -> [OutboxEntry] { inner.load(account: account, document: document) }
    func append(_ entry: OutboxEntry, account: String, document: String) {
        appended.append(entry)
        inner.append(entry, account: account, document: document)
    }
    func replace(with entries: [OutboxEntry], account: String, document: String) {
        inner.replace(with: entries, account: account, document: document)
    }
}

/// The persistent outbox: unsent Yjs updates survive quit and crash (per account and document),
/// are replayed on the next open, and are skipped when the server already has them.
@MainActor
struct OutboxTests {
    let mock = MockInterlinedList()

    func session() async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        return try #require(manager.active)
    }

    func serverTree(_ id: String) throws -> PMNode {
        try YrsDocument(state: try #require(mock.yjsState(documentID: id))).prosemirrorJSON()
    }

    func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("il-outbox-\(UUID().uuidString)")
    }

    // MARK: Storage

    @Test func fileStorageAppendsReplacesAndSurvivesATornWrite() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = FileOutboxStorage(directory: dir)
        let a = OutboxEntry(client: 7, start: 0, end: 3, update: Data([1, 2, 3]))
        let b = OutboxEntry(client: 7, start: 3, end: 3, update: Data(repeating: 9, count: 300))
        storage.append(a, account: "u_ada", document: "d/1")
        storage.append(b, account: "u_ada", document: "d/1")
        #expect(storage.load(account: "u_ada", document: "d/1") == [a, b])
        #expect(storage.load(account: "u_grace", document: "d/1").isEmpty, "per account")
        #expect(storage.fileURL(account: "u_ada", document: "d/1").lastPathComponent == "d_1.ilyjs")
        // A crash mid-append leaves a short record: it's ignored, the rest loads.
        let url = storage.fileURL(account: "u_ada", document: "d/1")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: FileOutboxStorage.encode(a).prefix(20))
        try handle.close()
        #expect(storage.load(account: "u_ada", document: "d/1") == [a, b])
        storage.replace(with: [b], account: "u_ada", document: "d/1")
        #expect(storage.load(account: "u_ada", document: "d/1") == [b])
        storage.replace(with: [], account: "u_ada", document: "d/1")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func entriesAreDedupedByStateVector() {
        let insert = OutboxEntry(client: 5, start: 10, end: 14, update: Data())
        #expect(!insert.isKnown(to: [5: 12]))
        #expect(insert.isKnown(to: [5: 14]))
        #expect(!insert.isKnown(to: [6: 100]))
        // A change that only deletes is known once the server has something later from that
        // client (every post carries the whole delete set).
        let delete = OutboxEntry(client: 5, start: 14, end: 14, update: Data())
        #expect(!delete.isKnown(to: [5: 14]))
        #expect(delete.isKnown(to: [5: 15]))
    }

    // MARK: Through the sync service

    @Test func editsMadeOfflineSurviveQuitAndAreSentOnTheNextOpen() async throws {
        let s = try await session()
        let id = try #require(mock.documentID(titled: "Welcome to Documents"))
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = FileOutboxStorage(directory: dir)

        // First session: offline the whole time.
        let offline = FlakyAPI(base: LiveDocumentSyncAPI(client: s.client, documents: s.documents))
        offline.failNextPosts = 1_000
        let first = YjsDocumentSync(documentID: id, api: offline, hub: nil, myUserID: s.me.id, clientID: 40,
                                    batchInterval: .milliseconds(10), outbox: storage)
        let bridge = try DocumentModelBridge(document: try await first.open())
        bridge.select(NSRange(location: 0, length: 0))
        bridge.textView.insertText("Offline ", replacementRange: NSRange(location: NSNotFound, length: 0))
        bridge.textView.insertNewline(nil)
        // A change that only deletes ("Welcome" → "Welcom").
        bridge.select(NSRange(location: bridge.text.utf16.count > 0 ? (bridge.text as NSString).range(of: "Welcome").location + 7 : 0, length: 0))
        bridge.textView.deleteBackward(nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(first.status == .offline(YjsDocumentSync.offlineMessage))
        #expect(first.status.title == "Not yet saved")
        #expect(first.shouldWarnOnClose)
        let stored = storage.load(account: s.me.id, document: id)
        #expect(stored.count == 3, "every local update is on disk before it's posted")
        #expect(stored.last?.start == stored.last?.end, "the Backspace only deleted")
        let expected = bridge.tree
        #expect(try serverTree(id) != expected)

        // Quit (or crash): the next launch opens the document with a new client ID.
        let second = YjsDocumentSync(documentID: id, api: LiveDocumentSyncAPI(client: s.client, documents: s.documents),
                                     hub: nil, myUserID: s.me.id, clientID: 41, batchInterval: .milliseconds(10), outbox: storage)
        let reopened = try await second.open()
        #expect(second.replayedCount == 3)
        #expect(try reopened.yrs.prosemirrorJSON() == expected, "the unsent edits are back before the editor shows")
        #expect(second.status == .saving)
        try await Task.sleep(for: .milliseconds(100))
        #expect(second.status == .saved)
        #expect(try serverTree(id) == expected)
        #expect(storage.load(account: s.me.id, document: id).isEmpty)
        #expect(!second.hasUnsentChanges)

        // A third open has nothing to replay.
        let third = YjsDocumentSync(documentID: id, api: LiveDocumentSyncAPI(client: s.client, documents: s.documents),
                                    hub: nil, myUserID: s.me.id, clientID: 42, outbox: storage)
        _ = try await third.open()
        #expect(third.replayedCount == 0 && third.status == .saved)
        await first.close()
    }

    @Test func entriesTheServerAlreadyHasAreNotReplayed() async throws {
        let s = try await session()
        let id = try #require(mock.documentID(titled: "Welcome to Documents"))
        let storage = RecordingOutboxStorage()
        let api = LiveDocumentSyncAPI(client: s.client, documents: s.documents)
        let online = YjsDocumentSync(documentID: id, api: api, hub: nil, myUserID: s.me.id, clientID: 50,
                                     batchInterval: .milliseconds(10), outbox: storage)
        let bridge = try DocumentModelBridge(document: try await online.open())
        bridge.select(NSRange(location: 0, length: 0))
        bridge.textView.insertText("Saved ", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(80))
        #expect(online.status == .saved)
        #expect(storage.load(account: s.me.id, document: id).isEmpty, "acknowledged entries leave the outbox")
        let posts = mock.postedYjsUpdates(documentID: id).count

        // A crash after the acknowledgement but before the outbox was rewritten.
        storage.replace(with: storage.appended, account: s.me.id, document: id)
        let reopened = YjsDocumentSync(documentID: id, api: api, hub: nil, myUserID: s.me.id, clientID: 51,
                                       batchInterval: .milliseconds(10), outbox: storage)
        _ = try await reopened.open()
        #expect(reopened.replayedCount == 0)
        #expect(reopened.status == .saved)
        try await Task.sleep(for: .milliseconds(40))
        #expect(mock.postedYjsUpdates(documentID: id).count == posts, "nothing is posted again")
        #expect(storage.load(account: s.me.id, document: id).isEmpty)
    }
}
