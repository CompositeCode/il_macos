import Foundation
import ILCore
import Testing
@testable import ILGrid

/// A fetcher whose pages answer at once, or hang until cancelled for chosen pages.
actor ScriptedFetcher: GridRowFetching {
    let rowCount: Int
    let reportedTotal: Int?
    var hangingPages: Set<Int> = []
    private(set) var requestedOffsets: [Int] = []
    private(set) var cancelledOffsets: [Int] = []
    private(set) var queries: [GridQuery] = []

    init(rowCount: Int, reportedTotal: Int? = nil) {
        self.rowCount = rowCount
        self.reportedTotal = reportedTotal
    }

    func hang(pages: Set<Int>) { hangingPages = pages }

    func fetchRows(query: GridQuery, offset: Int, limit: Int) async throws -> GridPage {
        requestedOffsets.append(offset)
        queries.append(query)
        if hangingPages.contains(offset / limit) {
            do { try await Task.sleep(for: .seconds(30)) } catch {
                cancelledOffsets.append(offset)
                throw error
            }
        }
        let end = min(offset + limit, rowCount)
        let rows = (offset..<max(end, offset)).map { GridRow(id: "r_\($0)", version: 1, position: "\($0)", data: ["n": .number(Double($0))]) }
        return GridPage(rows: rows, offset: offset, total: reportedTotal ?? rowCount, hasMore: end < rowCount)
    }
}

@MainActor
struct PagedRowCacheTests {
    func makeCache(_ fetcher: ScriptedFetcher, maxPages: Int = 30, delay: Duration = .zero, cap: Int? = nil) -> PagedRowCache {
        var configuration = PagedRowCache.Configuration()
        configuration.requestDelay = delay
        configuration.maxCachedPages = maxPages
        configuration.reportedTotalCap = cap
        configuration.maxConcurrentLoads = 8
        return PagedRowCache(fetcher: fetcher, configuration: configuration)
    }

    @Test func firstPageSetsTheCountAndPrefetchesAhead() async {
        let fetcher = ScriptedFetcher(rowCount: 1_000)
        let cache = makeCache(fetcher)
        var counts: [Int] = []
        cache.changeHandler = { if case .count(let count) = $0 { counts.append(count) } }
        cache.start()
        await cache.waitUntilIdle()
        #expect(cache.rowCount == 1_000)
        #expect(cache.isCountExact)
        #expect(counts == [1_000])
        // Visible page 0 + three pages ahead.
        #expect(cache.cachedPages == [0, 1, 2, 3])
        #expect(cache.row(at: 250)?.id == "r_250")
        #expect(cache.row(at: 450) == nil)
    }

    @Test func prefetchFollowsTheScrollDirection() async {
        let fetcher = ScriptedFetcher(rowCount: 2_000)
        let cache = makeCache(fetcher)
        cache.start()
        await cache.waitUntilIdle()
        var seen = await fetcher.requestedOffsets.count
        cache.visibleRangeDidChange(1_000..<1_030)   // forward: 1 behind, 3 ahead
        await cache.waitUntilIdle()
        #expect(await Set(fetcher.requestedOffsets.dropFirst(seen)) == [900, 1_000, 1_100, 1_200, 1_300])
        seen = await fetcher.requestedOffsets.count
        cache.visibleRangeDidChange(600..<630)       // backward: 3 ahead (up), 1 behind
        await cache.waitUntilIdle()
        // Page 3 is still cached from the first load; 4…7 are new.
        #expect(await Set(fetcher.requestedOffsets.dropFirst(seen)) == [400, 500, 600, 700])
        #expect(Set([3, 4, 5, 6, 7]).isSubset(of: Set(cache.cachedPages)))
    }

    @Test func pagesAreRequestedNearestFirst() async {
        let fetcher = ScriptedFetcher(rowCount: 5_000)
        let cache = makeCache(fetcher)
        cache.start()
        await cache.waitUntilIdle()
        let before = await fetcher.requestedOffsets.count
        cache.visibleRangeDidChange(2_050..<2_080)
        await cache.waitUntilIdle()
        let offsets = await Array(fetcher.requestedOffsets.dropFirst(before))
        #expect(offsets.first == 2_000) // the visible page goes out first
        #expect(Set(offsets) == [1_900, 2_000, 2_100, 2_200, 2_300])
    }

    @Test func evictsPagesFarthestFromTheWindow() async {
        let fetcher = ScriptedFetcher(rowCount: 10_000)
        let cache = makeCache(fetcher, maxPages: 6)
        cache.start()
        await cache.waitUntilIdle()
        for start in stride(from: 0, to: 6_000, by: 500) {
            cache.visibleRangeDidChange(start..<(start + 40))
            await cache.waitUntilIdle()
            #expect(cache.cachedPageCount <= 6)
        }
        #expect(!cache.cachedPages.contains(0))
        #expect(cache.cachedPages.contains(55))
        #expect(cache.row(at: 10) == nil)
        #expect(cache.row(at: 5_510)?.id == "r_5510")
    }

    @Test func scrollingAwayCancelsInFlightLoads() async throws {
        let fetcher = ScriptedFetcher(rowCount: 10_000)
        let cache = makeCache(fetcher)
        cache.start()
        await cache.waitUntilIdle()
        await fetcher.hang(pages: [20, 21, 22, 23, 24])
        cache.visibleRangeDidChange(2_100..<2_130)    // pages 20…24 hang
        try await Task.sleep(for: .milliseconds(50))
        #expect(cache.loadingPages == [20, 21, 22, 23, 24])
        cache.visibleRangeDidChange(8_000..<8_030)    // jump away
        #expect(cache.requestsCancelled == 5)
        #expect(cache.loadingPages.allSatisfy { $0 >= 79 })
        await cache.waitUntilIdle()
        // The hung requests saw the cancellation and nothing from them was stored.
        for _ in 0..<100 where await fetcher.cancelledOffsets.count < 5 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await Set(fetcher.cancelledOffsets) == [2_000, 2_100, 2_200, 2_300, 2_400])
        #expect(cache.row(at: 2_100) == nil)
        #expect(cache.row(at: 8_000) != nil)
    }

    @Test func requestDelaySkipsPagesThatFlyPast() async throws {
        let fetcher = ScriptedFetcher(rowCount: 50_000)
        // A delay far above the 5 ms steps, so a stalled scheduler on a busy CI runner can't let a request through.
        let cache = makeCache(fetcher, delay: .seconds(1))
        cache.start()
        await cache.waitUntilIdle()
        let before = await fetcher.requestedOffsets.count
        // A fling: a new window every 5 ms, never staying long enough for a request.
        for start in stride(from: 1_000, to: 30_000, by: 1_000) {
            cache.visibleRangeDidChange(start..<(start + 40))
            try await Task.sleep(for: .milliseconds(5))
        }
        await cache.waitUntilIdle()
        let offsets = await Array(fetcher.requestedOffsets.dropFirst(before))
        #expect(Set(offsets) == [28_900, 29_000, 29_100, 29_200, 29_300])
        #expect(cache.requestsCancelled > 50)
    }

    @Test func cappedTotalGrowsAsPagesLoad() async throws {
        let fetcher = ScriptedFetcher(rowCount: 10_250, reportedTotal: 10_000)
        let cache = makeCache(fetcher, cap: 10_000)
        cache.start()
        await cache.waitUntilIdle()
        #expect(cache.rowCount == 10_000)
        #expect(!cache.isCountExact)
        cache.visibleRangeDidChange(9_950..<9_990)
        try await Task.sleep(for: .milliseconds(1))
        // Page 99 had more after it: one page of headroom, then prefetch walks on until has_more is false.
        await cache.waitUntilIdle()
        #expect(cache.rowCount == 10_250)
        #expect(cache.isCountExact)
        #expect(cache.cachedPages.contains(102))
    }

    @Test func changingTheQueryStartsOverAndIgnoresStaleResults() async throws {
        let fetcher = ScriptedFetcher(rowCount: 3_000)
        let cache = makeCache(fetcher)
        cache.start()
        await cache.waitUntilIdle()
        await fetcher.hang(pages: [10])
        cache.visibleRangeDidChange(1_000..<1_030)
        try await Task.sleep(for: .milliseconds(20))
        var resets = 0
        cache.changeHandler = { if $0 == .reset { resets += 1 } }
        await fetcher.hang(pages: [])
        cache.setQuery(GridQuery(sort: GridSort(key: "n", direction: .descending)))
        #expect(resets == 1)
        #expect(cache.rowCount == 0)
        await cache.waitUntilIdle()
        #expect(cache.rowCount == 3_000)
        #expect(cache.row(at: 1_000) == nil)
        #expect(await fetcher.queries.last?.sort?.parameter == "n:desc")
    }

    @Test func localReplaceAndSwapNotifyTheTable() async {
        let fetcher = ScriptedFetcher(rowCount: 300)
        let cache = makeCache(fetcher)
        cache.start()
        await cache.waitUntilIdle()
        var changed: [IndexSet] = []
        cache.changeHandler = { if case .rows(let rows) = $0 { changed.append(rows) } }
        var row = try! #require(cache.row(at: 5))
        row.data["n"] = .number(-1)
        #expect(cache.replace(row) == 5)
        #expect(cache.row(at: 5)?.data["n"] == .number(-1))
        cache.swapRows(5, 6)
        #expect(cache.row(at: 5)?.id == "r_6")
        #expect(cache.row(at: 6)?.id == "r_5")
        #expect(changed == [IndexSet(integer: 5), IndexSet([5, 6])])
    }
}
