import Foundation
import ILCore
import Observation
import OSLog

private let logger = Logger(subsystem: "app.interlinedlist.mac", category: "GridPaging")

/// A windowed cache of row pages around the visible range.
///
/// - Loads the visible pages first, then prefetches more pages in the direction of travel.
/// - Waits `requestDelay` before issuing a request, so pages that fly past during a fast scroll or
///   scroller drag are never requested; leaving the window cancels the task (sleep or fetch).
/// - Keeps at most `maxCachedPages`; evicts the pages farthest from the visible range.
/// - Uses offset paging for random access (scroller jumps); `page.total` sizes the table and, when the
///   server reports its cap, the count grows as pages beyond it load.
@MainActor
@Observable
public final class PagedRowCache: GridDataSource {
    public struct Configuration: Sendable {
        public var pageSize: Int = 100
        /// Pages to prefetch beyond the visible range, in the direction of travel.
        public var prefetchAhead: Int = 3
        /// Pages to keep loaded behind the visible range.
        public var prefetchBehind: Int = 1
        public var maxCachedPages: Int = 30
        public var maxConcurrentLoads: Int = 4
        /// Debounce before a page request is sent; 0 sends at once.
        public var requestDelay: Duration = .milliseconds(40)
        /// The server's cap on `page.total` (`maximum: 10000` in the contract). `nil` = exact totals.
        public var reportedTotalCap: Int? = 10_000

        public init() {}
    }

    public let configuration: Configuration
    @ObservationIgnored private let fetcher: any GridRowFetching

    public private(set) var query: GridQuery
    public private(set) var rowCount: Int = 0
    /// False while the count is a lower-bound estimate (the server capped `total`).
    public private(set) var isCountExact = true
    public private(set) var lastError: String?
    public private(set) var requestsIssued = 0
    public private(set) var requestsCancelled = 0
    public private(set) var cachedPageCount = 0
    public private(set) var inflightCount = 0

    @ObservationIgnored private var pages: [Int: [GridRow]] = [:]
    @ObservationIgnored private var loading: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var wanted: [Int] = []
    @ObservationIgnored private var visiblePages: ClosedRange<Int> = 0...0
    @ObservationIgnored private var lastVisibleStart = 0
    @ObservationIgnored private var lastVisibleRange: Range<Int>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored public var changeHandler: (@MainActor (GridDataSourceChange) -> Void)?

    public init(fetcher: any GridRowFetching, query: GridQuery = GridQuery(), configuration: Configuration = Configuration()) {
        self.fetcher = fetcher
        self.query = query
        self.configuration = configuration
    }

    // MARK: GridDataSource

    public func row(at index: Int) -> GridRow? {
        guard index >= 0 else { return nil }
        let page = index / configuration.pageSize
        guard let rows = pages[page] else { return nil }
        let offset = index - page * configuration.pageSize
        return offset < rows.count ? rows[offset] : nil
    }

    public func visibleRangeDidChange(_ range: Range<Int>) {
        let size = configuration.pageSize
        let first = max(range.lowerBound, 0) / size
        let last = max(range.upperBound - 1, range.lowerBound, 0) / size
        let forward = range.lowerBound >= lastVisibleStart
        lastVisibleStart = range.lowerBound
        lastVisibleRange = range
        visiblePages = first...max(first, last)
        let ahead = configuration.prefetchAhead, behind = configuration.prefetchBehind
        let lower = first - (forward ? behind : ahead)
        let upper = last + (forward ? ahead : behind)
        let lastPage = rowCount == 0 ? 0 : (rowCount - 1) / size
        // Visible pages first, then nearest prefetch pages.
        let candidates = Array(max(lower, 0)...max(min(upper, lastPage), 0))
        wanted = candidates.sorted { distance($0) < distance($1) }
        reconcile()
    }

    // MARK: Lifecycle

    /// Loads the first page (learns the total) and the pages around it.
    public func start() {
        if rowCount == 0, loading.isEmpty { wanted = [0]; reconcile() }
    }

    /// New filter/sort/search: drops everything and starts over (cursors and offsets depend on them).
    public func setQuery(_ newQuery: GridQuery) {
        guard newQuery != query else { return }
        query = newQuery
        reset()
        start()
    }

    /// Drops cached pages and in-flight loads (after a bulk change), keeping the count.
    public func invalidate(keepCount: Bool = true) {
        if keepCount {
            generation += 1
            cancelAll()
            pages.removeAll()
            updateStats()
            changeHandler?(.reset)
            reconcile()
        } else {
            reset()
            start()
        }
    }

    /// Suspends until nothing is loading or waiting to load (tests and the benchmark).
    public func waitUntilIdle() async {
        if loading.isEmpty { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    public var cachedPages: [Int] { pages.keys.sorted() }
    public var loadingPages: [Int] { loading.keys.sorted() }

    // MARK: Local mutations (optimistic edits, acknowledged moves)

    /// Global index of a cached row.
    public func index(ofRowID id: String) -> Int? {
        for (page, rows) in pages {
            if let offset = rows.firstIndex(where: { $0.id == id }) { return page * configuration.pageSize + offset }
        }
        return nil
    }

    /// Replaces a cached row in place (by ID) and notifies the table.
    @discardableResult
    public func replace(_ row: GridRow) -> Int? {
        guard let index = index(ofRowID: row.id) else { return nil }
        let page = index / configuration.pageSize
        pages[page]?[index - page * configuration.pageSize] = row
        changeHandler?(.rows(IndexSet(integer: index)))
        return index
    }

    /// Swaps two cached rows (Alt+↑/↓ after the server acknowledged the move).
    public func swapRows(_ a: Int, _ b: Int) {
        guard let rowA = row(at: a), let rowB = row(at: b) else { return }
        set(rowB, at: a)
        set(rowA, at: b)
        changeHandler?(.rows(IndexSet([a, b])))
    }

    /// Rows appended at the end (paste beyond the last row): bump the count; loads fill them.
    public func appendCount(_ added: Int) {
        guard added > 0 else { return }
        let oldLastPage = rowCount > 0 ? (rowCount - 1) / configuration.pageSize : 0
        rowCount += added
        // A partial last page is now stale (the new rows belong to it); a full one is still right.
        if let rows = pages[oldLastPage], rows.count < configuration.pageSize { pages.removeValue(forKey: oldLastPage) }
        updateStats()
        changeHandler?(.count(rowCount))
        if let lastVisibleRange { visibleRangeDidChange(lastVisibleRange) } else { reconcile() }
    }

    private func set(_ row: GridRow, at index: Int) {
        let page = index / configuration.pageSize
        pages[page]?[index - page * configuration.pageSize] = row
    }

    // MARK: Loading

    private func distance(_ page: Int) -> Int {
        if visiblePages.contains(page) { return 0 }
        return page < visiblePages.lowerBound ? visiblePages.lowerBound - page : page - visiblePages.upperBound
    }

    private func reconcile() {
        let wantedSet = Set(wanted)
        // Cancel loads that scrolled out of the window.
        for (page, task) in loading where !wantedSet.contains(page) {
            task.cancel()
            loading.removeValue(forKey: page)
            requestsCancelled += 1
        }
        // Start loads for missing pages, nearest first, within the concurrency budget.
        for page in wanted where pages[page] == nil && loading[page] == nil {
            guard loading.count < configuration.maxConcurrentLoads else { break }
            load(page)
        }
        evict(keeping: wantedSet)
        updateStats()
        resumeIdleWaitersIfNeeded()
    }

    private func load(_ page: Int) {
        let generation = generation
        let query = query
        let pageSize = configuration.pageSize
        // No debounce for the first page: nothing is on screen yet, so it can't be scrolled past.
        let delay = rowCount == 0 ? .zero : configuration.requestDelay
        let fetcher = fetcher
        loading[page] = Task { @MainActor [weak self] in
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                try Task.checkCancellation()
                self?.requestsIssued += 1
                let result = try await fetcher.fetchRows(query: query, offset: page * pageSize, limit: pageSize)
                try Task.checkCancellation()
                self?.apply(result, page: page, generation: generation)
            } catch is CancellationError {
                // Scrolled away or query changed; the reconcile that cancelled us already cleaned up.
            } catch {
                self?.fail(error, page: page, generation: generation)
            }
        }
    }

    private func apply(_ result: GridPage, page: Int, generation: Int) {
        guard generation == self.generation else { return }
        loading.removeValue(forKey: page)
        pages[page] = result.rows
        lastError = nil
        let countChanged = updateCount(from: result)
        updateStats()
        if countChanged {
            changeHandler?(.count(rowCount))
            // The count decides how far the window can reach: recompute it.
            visibleRangeDidChange(lastVisibleRange ?? 0..<min(rowCount, configuration.pageSize))
        }
        let start = page * configuration.pageSize
        changeHandler?(.rows(IndexSet(integersIn: start..<(start + result.rows.count))))
        reconcile()
    }

    private func fail(_ error: any Error, page: Int, generation: Int) {
        guard generation == self.generation else { return }
        loading.removeValue(forKey: page)
        lastError = ILError.from(error).message
        logger.error("Page \(page) failed: \(error.localizedDescription, privacy: .public)")
        updateStats()
        resumeIdleWaitersIfNeeded()
    }

    /// Returns true when `rowCount` changed.
    private func updateCount(from result: GridPage) -> Bool {
        let old = rowCount
        let loadedEnd = result.offset + result.rows.count
        if !result.hasMore {
            rowCount = loadedEnd
            isCountExact = true
        } else if let total = result.total {
            if let cap = configuration.reportedTotalCap, total >= cap {
                // Lower bound only: keep one page of headroom past what we've seen so scrolling continues.
                rowCount = max(rowCount, total, loadedEnd + configuration.pageSize)
                isCountExact = false
            } else {
                rowCount = total
                isCountExact = true
            }
        } else {
            rowCount = max(rowCount, loadedEnd + configuration.pageSize)
            isCountExact = false
        }
        return rowCount != old
    }

    private func evict(keeping wantedSet: Set<Int>) {
        let excess = pages.count - configuration.maxCachedPages
        guard excess > 0 else { return }
        let victims = pages.keys.filter { !wantedSet.contains($0) }.sorted { distance($0) > distance($1) }.prefix(excess)
        for page in victims { pages.removeValue(forKey: page) }
    }

    private func cancelAll() {
        for task in loading.values { task.cancel() }
        requestsCancelled += loading.count
        loading.removeAll()
    }

    private func reset() {
        generation += 1
        cancelAll()
        pages.removeAll()
        wanted = []
        rowCount = 0
        isCountExact = true
        lastVisibleStart = 0
        lastVisibleRange = nil
        updateStats()
        changeHandler?(.reset)
        resumeIdleWaitersIfNeeded()
    }

    private func updateStats() {
        if cachedPageCount != pages.count { cachedPageCount = pages.count }
        if inflightCount != loading.count { inflightCount = loading.count }
    }

    private func resumeIdleWaitersIfNeeded() {
        guard loading.isEmpty, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
