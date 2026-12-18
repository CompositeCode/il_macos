import Foundation
import ILCore
import Testing
@testable import ILGrid

/// A writer that always fails, to check rollback.
struct FailingWriter: GridRowWriting {
    let error: GridWriteError
    func patchRow(id: String, changes: [String: JSONValue], expect: [String: JSONValue], ifMatchVersion: Int) async throws -> GridRow { throw error }
    func createRows(_ rows: [[String: JSONValue]]) async throws -> [GridRow] { throw error }
    func moveRow(id: String, to placement: GridRowPlacement) async throws -> GridRow { throw error }
}

@MainActor
struct GridEditControllerTests {
    let server = SimulatedListServer(rowCount: 300, latency: 0...0, writeLatency: 0.02...0.02)

    func makeCache() async -> PagedRowCache {
        var configuration = PagedRowCache.Configuration()
        configuration.requestDelay = .zero
        let cache = PagedRowCache(fetcher: server, configuration: configuration)
        cache.start()
        await cache.waitUntilIdle()
        return cache
    }

    @Test func editIsOptimisticThenTakesTheServerRow() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: server)
        let before = try #require(cache.row(at: 3))
        let task = Task { await editor.commit(rowIndex: 3, key: "title", value: "Hello") }
        await Task.yield()
        #expect(cache.row(at: 3)?.data["title"] == "Hello")   // shown before the server answers
        #expect(cache.row(at: 3)?.version == before.version)
        guard case .saved(let saved) = await task.value else { Issue.record("expected saved"); return }
        #expect(saved.version == before.version + 1)
        #expect(cache.row(at: 3) == saved)
        #expect(editor.lastRoundTrip != nil)
        #expect(await editor.commit(rowIndex: 3, key: "title", value: "Hello") == .unchanged)
    }

    @Test func conflictingEditShowsTheirsAndCallsTheHook() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: server)
        var hooked: GridEditConflict?
        editor.onConflict = { hooked = $0 }
        let row = try #require(cache.row(at: 7))
        let original = row.data["title"]
        await server.simulateRemoteEdit(rowID: row.id, key: "title", value: "Theirs")
        let outcome = await editor.commit(rowIndex: 7, key: "title", value: "Mine")
        guard case .conflict(let conflict) = outcome else { Issue.record("expected conflict, got \(outcome)"); return }
        #expect(conflict == hooked)
        #expect(conflict.conflicts == [GridConflict(key: "title", base: original ?? .null, mine: "Mine", theirs: "Theirs")])
        // The cache now shows the server's current row (not the optimistic value).
        #expect(cache.row(at: 7)?.data["title"] == "Theirs")
        #expect(cache.row(at: 7)?.version == row.version + 1)

        // Keep mine: re-sent against the current version, expecting theirs.
        guard case .saved(let saved) = await editor.resolve(conflict, choices: ["title": .keepMine]) else { Issue.record("expected saved"); return }
        #expect(saved.data["title"] == "Mine")
        #expect(await server.row(id: row.id)?.data["title"] == "Mine")
    }

    @Test func staleVersionStillMergesWhenOtherKeysChanged() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: server)
        let row = try #require(cache.row(at: 9))
        await server.simulateRemoteEdit(rowID: row.id, key: "title", value: "Someone else")
        guard case .saved(let saved) = await editor.commit(rowIndex: 9, key: "qty", value: 77) else { Issue.record("expected merge"); return }
        #expect(saved.data["qty"] == 77)
        #expect(saved.data["title"] == "Someone else")
        #expect(saved.version == row.version + 2)
    }

    @Test func takeTheirsSendsNothingForThatKey() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: server)
        let row = try #require(cache.row(at: 11))
        await server.simulateRemoteEdit(rowID: row.id, key: "title", value: "Theirs")
        guard case .conflict(let conflict) = await editor.commit(rowIndex: 11, key: "title", value: "Mine") else { Issue.record("expected conflict"); return }
        #expect(await editor.resolve(conflict, choices: ["title": .takeTheirs]) == .unchanged)
        #expect(cache.row(at: 11)?.data["title"] == "Theirs")
    }

    @Test func otherFailuresRollBack() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: FailingWriter(error: .validationFailed(["qty": "Too big"])))
        var errors: [String] = []
        editor.onError = { errors.append($0) }
        let before = try #require(cache.row(at: 2))
        #expect(await editor.commit(rowIndex: 2, key: "qty", value: 1e9) == .failed("qty: Too big"))
        #expect(cache.row(at: 2) == before)
        #expect(errors == ["qty: Too big"])
        #expect(await editor.commit(rowIndex: 5_000, key: "qty", value: 1) == .notLoaded)
    }

    @Test func moveSwapsAfterTheServerAgrees() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: server)
        let a = try #require(cache.row(at: 20)), b = try #require(cache.row(at: 21))
        #expect(await editor.move(rowIndex: 21, .up))
        #expect(cache.row(at: 20)?.id == b.id)
        #expect(cache.row(at: 21)?.id == a.id)
        let page = try await server.fetchRows(query: GridQuery(), offset: 20, limit: 2)
        #expect(page.rows.map(\.id) == [b.id, a.id])
        #expect(await editor.move(rowIndex: 0, .up) == false)
    }

    @Test func pasteAppliesUpdatesAndBatchCreates() async throws {
        let cache = await makeCache()
        let editor = GridEditController(cache: cache, writer: server)
        let fields = server.fields
        let plan = GridPastePlanner.plan(cells: TSV.parse("A\tdone\nB\ttodo\nC\tdoing"), anchorRow: 298, anchorColumn: 0,
                                         fields: fields, rowCount: cache.rowCount) { cache.row(at: $0) }
        #expect(plan.isValid)
        #expect(plan.newRowCount == 1)
        cache.visibleRangeDidChange(270..<300)
        await cache.waitUntilIdle()
        let result = await editor.apply(plan)
        #expect(result.saved == plan.updates.count)
        #expect(result.created == 1)
        await cache.waitUntilIdle()
        #expect(cache.rowCount == 301)
        #expect(await server.count == 301)
        #expect(cache.row(at: 298)?.data["title"] == "A")
        cache.visibleRangeDidChange(280..<301)
        await cache.waitUntilIdle()
        #expect(cache.row(at: 300)?.data["title"] == "C")
    }
}
