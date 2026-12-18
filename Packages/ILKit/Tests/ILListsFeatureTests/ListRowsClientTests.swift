import Foundation
import ILMock
import Testing
@testable import ILCore
@testable import ILGrid
@testable import ILListsFeature

/// The live rows client: the grid's fetch/write seams over `session.lists` (S-2 §5).
@MainActor
struct ListRowsClientTests {
    let mock = MockInterlinedList()

    @Test func fetchesPagesWithTotalFilterSortAndSearch() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let client = ListRowsClient(listID: list.id, api: session.lists)
        let first = try await client.fetchRows(query: GridQuery(), offset: 0, limit: 3)
        #expect(first.rows.count == 3)
        #expect(first.total == 4)
        #expect(first.hasMore)
        let rest = try await client.fetchRows(query: GridQuery(), offset: 3, limit: 3)
        #expect(rest.rows.count == 1)
        #expect(!rest.hasMore)
        let done = try await client.fetchRows(query: GridQuery(filter: ["all": [["field": "status", "op": "eq", "value": "done"]]],
                                                               sort: GridSort(key: "rating", direction: .descending)), offset: 0, limit: 100)
        #expect(done.rows.map { $0.data["rating"] } == [5, 3])
        let search = try await client.fetchRows(query: GridQuery(search: "babbage"), offset: 0, limit: 100)
        #expect(search.rows.count == 1)
        #expect(client.knownVersion(of: first.rows[0].id) == 1)
    }

    @Test func writesMapConflictsValidationAndMoves() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let client = ListRowsClient(listID: list.id, api: session.lists)
        let rows = try await client.fetchRows(query: GridQuery(), offset: 0, limit: 100).rows
        let saved = try await client.patchRow(id: rows[0].id, changes: ["rating": 4], expect: ["rating": 5], ifMatchVersion: rows[0].version)
        #expect(saved.version == rows[0].version + 1)
        #expect(client.knownVersion(of: rows[0].id) == saved.version)

        // Someone else changes the same key: the stale edit becomes a conflict carrying the server's row.
        _ = try await session.lists.updateRow(list.id, RowItem(saved), changes: ["rating": 1])
        do {
            _ = try await client.patchRow(id: rows[0].id, changes: ["rating": 2], expect: ["rating": 4], ifMatchVersion: saved.version)
            Issue.record("expected a conflict")
        } catch GridWriteError.versionConflict(let conflicts, let current) {
            #expect(conflicts.map(\.key) == ["rating"])
            #expect(conflicts.first?.theirs == 1)
            #expect(current.data["rating"] == 1)
        }

        // Required fields map to validation errors by key.
        do {
            _ = try await client.createRows([["author": "Nobody"]])
            Issue.record("expected validation failure")
        } catch let error as GridWriteError {
            if case .validationFailed = error {} else if case .other = error {} else { Issue.record("unexpected \(error)") }
        }

        let created = try await client.createRows([["title": "Pasted A"], ["title": "Pasted B"]])
        #expect(created.count == 2)
        let moved = try await client.moveRow(id: created[1].id, to: .before(rowID: rows[0].id))
        #expect(moved.version == created[1].version + 1, "the known version was sent as If-Match")
        #expect(try await session.lists.rowsPage(list.id).rows.first?.id == created[1].id)

        do {
            _ = try await client.patchRow(id: "r_missing", changes: ["title": "x"], expect: [:], ifMatchVersion: 1)
            Issue.record("expected not found")
        } catch let error as GridWriteError {
            #expect(error == .notFound)
        }
    }

    @Test func pagesPastTenThousandWalkFromTheNearestCursor() async throws {
        let api = LargeListAPI(total: 10_450)
        let client = ListRowsClient(listID: "l_big", api: api)
        // Within the offset limit: one request with `offset`.
        let atLimit = try await client.fetchRows(query: GridQuery(), offset: 10_000, limit: 100)
        #expect(atLimit.rows.first?.id == "r_10000")
        #expect(api.requests == [.init(offset: 10_000, cursor: nil, limit: 100)])

        // Past it: continue from the cursor the 10,000 page returned (no extra base request).
        api.resetLog()
        let next = try await client.fetchRows(query: GridQuery(), offset: 10_200, limit: 100)
        #expect(next.rows.map(\.id) == (10_200..<10_300).map { "r_\($0)" })
        #expect(api.requests.allSatisfy { $0.offset == nil }, "cursor requests only")
        #expect(api.requests.count == 2, "walk 10,100 → 10,200, then the page")
        #expect(next.total == 10_000, "the capped total is passed through for the cache's estimate")

        // A page whose start was seen: one request.
        api.resetLog()
        let after = try await client.fetchRows(query: GridQuery(), offset: 10_300, limit: 100)
        #expect(after.rows.count == 100)
        #expect(api.requests.count == 1)

        // A different query has no cursors yet: base page at 9,900, then walk.
        api.resetLog()
        let other = try await client.fetchRows(query: GridQuery(sort: GridSort(key: "n", direction: .ascending)), offset: 10_100, limit: 100)
        #expect(other.rows.first?.id == "r_10100")
        #expect(api.requests.first == .init(offset: 9_900, cursor: nil, limit: 100))
        #expect(api.requests.count == 3)
    }

    @Test func pagedCacheGrowsPastTheCappedTotal() async throws {
        let api = LargeListAPI(total: 10_450)
        let cache = PagedRowCache(fetcher: ListRowsClient(listID: "l_big", api: api), configuration: immediatePaging)
        cache.start()
        await cache.waitUntilIdle()
        #expect(cache.rowCount == 10_000)
        #expect(!cache.isCountExact)
        cache.visibleRangeDidChange(9_960..<10_000)
        await cache.waitUntilIdle()
        #expect(cache.rowCount > 10_000, "the count grows as pages past the cap load")
        cache.visibleRangeDidChange(10_400..<10_450)
        await cache.waitUntilIdle()
        #expect(cache.row(at: 10_449)?.id == "r_10449")
        #expect(cache.rowCount == 10_450)
        #expect(cache.isCountExact, "the last page has no more")
    }
}
