import Foundation
import ILCore
import ILGrid

/// The row operations the grid needs from the Lists service (Dependency Inversion: tests can fake it).
public protocol ListRowsAPI: Sendable {
    func rowsPage(_ id: String, viewID: String?, filter: JSONValue?, sort: String?, search: String?,
                  offset: Int?, cursor: String?, limit: Int, includeTotal: Bool) async throws -> RowsPage
    func row(_ listID: String, rowID: String) async throws -> RowItem
    func patchRow(_ listID: String, rowID: String, version: Int, changes: [String: JSONValue],
                  expect: [String: JSONValue]) async throws -> RowSaveResult
    func batchAddRows(_ id: String, rows: [[String: JSONValue]], idempotencyKey: String) async throws -> [RowItem]
    func moveRow(_ listID: String, rowID: String, version: Int?, after: String?, before: String?) async throws -> RowItem
    func deleteRows(_ listID: String, ids: [String]) async throws -> [String]
    func restoreRow(_ listID: String, rowID: String) async throws -> RowItem
}

extension ListService: ListRowsAPI {}

/// Live `GridRowFetching` + `GridRowWriting` over `GET/PATCH/POST/PUT /v1/lists/{id}/rows…`
/// (docs/spikes/S-2-data-grid.md §5).
///
/// - Offsets up to `maxOffset` (the contract's `offset` maximum, 10,000) use numbered pages for random
///   access. Deeper pages continue from the nearest cursor seen for the same query, walking forward
///   page by page if needed (A-27/A-28: the API can't jump past row 10,000 directly).
/// - Remembers each row's version so moves can send `If-Match` and realtime events can tell stale rows.
public final class ListRowsClient: GridRowFetching, GridRowWriting, @unchecked Sendable {
    public static let maxOffset = 10_000

    public let listID: String
    private let api: any ListRowsAPI
    private let lock = NSLock()
    private var versions: [String: Int] = [:]
    /// Canonical query → row offset → cursor that continues at that offset.
    private var cursors: [String: [Int: String]] = [:]
    private var _requests = 0

    public init(listID: String, api: any ListRowsAPI) {
        self.listID = listID
        self.api = api
    }

    /// Requests sent (tests, status bar diagnostics).
    public var requestCount: Int { lock.withLock { _requests } }

    /// The last version seen for a row (from a page, an edit or a refetch).
    public func knownVersion(of rowID: String) -> Int? { lock.withLock { versions[rowID] } }

    public func noteVersion(_ version: Int, of rowID: String) {
        lock.withLock { versions[rowID] = max(versions[rowID] ?? 0, version) }
    }

    // MARK: GridRowFetching

    public func fetchRows(query: GridQuery, offset: Int, limit: Int) async throws -> GridPage {
        let key = Self.key(for: query)
        let page: RowsPage
        if offset <= Self.maxOffset {
            page = try await request(query, offset: offset, cursor: nil, limit: limit)
        } else {
            let cursor = try await cursor(reaching: offset, query: query, key: key)
            page = try await request(query, offset: nil, cursor: cursor, limit: limit)
        }
        record(page, at: offset, key: key)
        return GridPage(rows: page.rows.map(GridRow.init), offset: offset, total: page.total, hasMore: page.hasMore, nextCursor: page.nextCursor)
    }

    private func request(_ query: GridQuery, offset: Int?, cursor: String?, limit: Int) async throws -> RowsPage {
        lock.withLock { _requests += 1 }
        return try await api.rowsPage(listID, viewID: query.viewID, filter: query.filter, sort: query.sort?.parameter, search: query.search,
                                      offset: offset, cursor: cursor, limit: min(limit, GridQuery.maxPageSize), includeTotal: true)
    }

    private func record(_ page: RowsPage, at offset: Int, key: String) {
        lock.withLock {
            for row in page.rows { versions[row.id] = max(versions[row.id] ?? 0, row.version) }
            if let next = page.nextCursor, page.hasMore { cursors[key, default: [:]][offset + page.rows.count] = next }
        }
    }

    /// A cursor that continues exactly at `offset`, walking forward from the nearest known one.
    private func cursor(reaching offset: Int, query: GridQuery, key: String) async throws -> String {
        var (start, cursor) = lock.withLock { () -> (Int, String?) in
            let known = (cursors[key] ?? [:]).filter { $0.key <= offset }.max { $0.key < $1.key }
            return known.map { ($0.key, $0.value) } ?? (0, nil)
        }
        if cursor == nil {
            // Nothing cached past the offset limit yet: the page ending at the limit gives the first cursor.
            let base = Self.maxOffset - GridQuery.maxPageSize
            let page = try await request(query, offset: base, cursor: nil, limit: GridQuery.maxPageSize)
            record(page, at: base, key: key)
            guard page.hasMore, let next = page.nextCursor else { throw Self.gone }
            (start, cursor) = (base + page.rows.count, next)
        }
        while start < offset, let current = cursor {
            try Task.checkCancellation()
            let page = try await request(query, offset: nil, cursor: current, limit: min(GridQuery.maxPageSize, offset - start))
            record(page, at: start, key: key)
            guard page.hasMore, let next = page.nextCursor, !page.rows.isEmpty else {
                throw Self.gone
            }
            start += page.rows.count
            cursor = next
        }
        guard let cursor else { throw Self.gone }
        return cursor
    }

    static let gone = ILError(kind: .api(status: 404, code: "not_found"), message: "Those rows aren't there any more.")

    /// Cursors depend on filter, sort and search; numbered offsets do too.
    static func key(for query: GridQuery) -> String {
        [query.viewID ?? "", query.filter.map { $0.jsonString() } ?? "", query.sort?.parameter ?? "", query.search ?? ""].joined(separator: "\u{1F}")
    }

    /// Drops cursors (after rows were added, deleted or moved, offsets shift).
    public func forgetCursors() { lock.withLock { cursors.removeAll() } }

    // MARK: GridRowWriting

    public func patchRow(id: String, changes: [String: JSONValue], expect: [String: JSONValue], ifMatchVersion: Int) async throws -> GridRow {
        do {
            switch try await api.patchRow(listID, rowID: id, version: ifMatchVersion, changes: changes, expect: expect) {
            case .saved(let row):
                noteVersion(row.version, of: row.id)
                return GridRow(row)
            case .conflict(let conflicts, let current):
                var server = current
                if server == nil { server = try await api.row(listID, rowID: id) }
                guard let server else { throw GridWriteError.notFound }
                noteVersion(server.version, of: server.id)
                throw GridWriteError.versionConflict(conflicts: conflicts.map { GridConflict(key: $0.key, base: $0.base, mine: $0.mine, theirs: $0.theirs) },
                                                     current: GridRow(server))
            }
        } catch let error as GridWriteError {
            throw error
        } catch {
            throw Self.gridError(error)
        }
    }

    public func createRows(_ rows: [[String: JSONValue]]) async throws -> [GridRow] {
        do {
            let created = try await api.batchAddRows(listID, rows: rows, idempotencyKey: UUID().uuidString)
            for row in created { noteVersion(row.version, of: row.id) }
            forgetCursors()
            return created.map(GridRow.init)
        } catch {
            throw Self.gridError(error)
        }
    }

    public func moveRow(id: String, to placement: GridRowPlacement) async throws -> GridRow {
        do {
            let after: String?, before: String?
            switch placement {
            case .after(let rowID): (after, before) = (rowID, nil)
            case .before(let rowID): (after, before) = (nil, rowID)
            }
            let moved = try await api.moveRow(listID, rowID: id, version: knownVersion(of: id), after: after, before: before)
            noteVersion(moved.version, of: moved.id)
            forgetCursors()
            return GridRow(moved)
        } catch {
            throw Self.gridError(error)
        }
    }

    /// Maps service errors into what the grid understands, at the boundary.
    static func gridError(_ error: any Error) -> GridWriteError {
        let failure = ILError.from(error)
        if failure.status == 404 { return .notFound }
        if failure.status == 422, !failure.fields.isEmpty { return .validationFailed(failure.fields) }
        return .other(failure.message)
    }
}

// MARK: - Model mapping

extension GridRow {
    init(_ row: RowItem) {
        self.init(id: row.id, version: row.version, position: row.position, data: row.data)
    }
}

extension RowItem {
    init(_ row: GridRow) {
        self.init(id: row.id, data: row.data, version: row.version, position: row.position)
    }
}

extension GridField {
    /// A grid column for a list field, with the view's width when it stores one.
    init(_ field: FieldItem, width: Double? = nil) {
        let type = GridFieldType(rawValue: field.type) ?? .text
        let options = field.options.map { GridFieldOption(value: $0.value, label: $0.label) }
        let defaultWidth: Double = switch type {
        case .boolean, .rating: 90
        case .textarea, .markdown: 220
        case .number, .currency, .duration, .date: 110
        default: 150
        }
        self.init(key: field.key, label: field.label, type: type, options: options,
                  ratingMax: field.validation?["max"]?.intValue ?? 5, currencyCode: field.validation?["currency"]?.stringValue,
                  width: width ?? defaultWidth, isMultiple: field.validation?["multiple"]?.boolValue == true,
                  referenceListID: field.validation?["list_id"]?.stringValue)
    }
}
