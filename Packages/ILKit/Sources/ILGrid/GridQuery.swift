import Foundation
import ILCore

/// A single sort key, as the API sorts by one key only (`<field>:asc|desc`).
public struct GridSort: Hashable, Sendable {
    public enum Direction: String, Sendable { case ascending = "asc", descending = "desc" }

    /// Built-in keys the API accepts besides field keys.
    public static let systemKeys: Set<String> = ["position", "created_at", "updated_at"]

    public var key: String
    public var direction: Direction

    public init(key: String, direction: Direction = .ascending) {
        self.key = key
        self.direction = direction
    }

    /// The `sort` query parameter.
    public var parameter: String { "\(key):\(direction.rawValue)" }

    /// Parses `key`, `key:asc` or `key:desc` (the API defaults to ascending).
    public init?(parameter: String) {
        let parts = parameter.split(separator: ":", omittingEmptySubsequences: false)
        guard let first = parts.first, !first.isEmpty, parts.count <= 2 else { return nil }
        let direction: Direction
        if parts.count == 2 {
            guard let parsed = Direction(rawValue: String(parts[1])) else { return nil }
            direction = parsed
        } else {
            direction = .ascending
        }
        self.init(key: String(first), direction: direction)
    }

    /// Header-click cycle for one column: unsorted → ascending → descending → unsorted (back to `position`).
    /// Clicking another column starts it ascending and drops the old key, since only one key is supported.
    public static func next(after current: GridSort?, clicking key: String) -> GridSort? {
        guard let current, current.key == key else { return GridSort(key: key, direction: .ascending) }
        switch current.direction {
        case .ascending: return GridSort(key: key, direction: .descending)
        case .descending: return nil
        }
    }
}

public enum GridQueryError: Error, Equatable, Sendable {
    /// The top level of `filter` must be a group with exactly one of `all` / `any`.
    case filterNotAGroup
    case filterTooDeep
    case unknownSortKey(String)
}

/// Server-side filter, sort and search for `GET /v1/lists/{id}/rows`. Keep it the same while paging:
/// the cursor encodes the sort value.
public struct GridQuery: Hashable, Sendable {
    public var viewID: String?
    /// A `RuleGroup` (`{"all": [...]}` or `{"any": [...]}`).
    public var filter: JSONValue?
    public var sort: GridSort?
    /// `q`: case-insensitive substring match on any cell.
    public var search: String?

    public static let maxPageSize = 100
    public static let maxFilterDepth = 8

    public init(viewID: String? = nil, filter: JSONValue? = nil, sort: GridSort? = nil, search: String? = nil) {
        self.viewID = viewID
        self.filter = filter
        self.sort = sort
        self.search = search
    }

    /// Checks the filter shape and the sort key against the list's fields before a request is made.
    public func validate(fields: [GridField]) throws {
        if let filter { try Self.validateGroup(filter, depth: 1) }
        if let sort, !GridSort.systemKeys.contains(sort.key), !fields.contains(where: { $0.key == sort.key }) {
            throw GridQueryError.unknownSortKey(sort.key)
        }
    }

    private static func validateGroup(_ value: JSONValue, depth: Int) throws {
        guard depth <= maxFilterDepth else { throw GridQueryError.filterTooDeep }
        guard let object = value.objectValue, object.count == 1,
              let items = (object["all"] ?? object["any"])?.arrayValue else { throw GridQueryError.filterNotAGroup }
        for item in items where item["all"] != nil || item["any"] != nil {
            try validateGroup(item, depth: depth + 1)
        }
    }

    /// Query items for one page. Offset paging gives random access for scroller jumps; `cursor` (when
    /// given) wins on the server and is used for sequential continuation.
    public func queryItems(limit: Int, offset: Int? = nil, cursor: String? = nil, includeTotal: Bool = true) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), Self.maxPageSize)))]
        if let cursor {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        } else if let offset, offset > 0 {
            items.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if includeTotal { items.append(URLQueryItem(name: "include", value: "total")) }
        if let viewID { items.append(URLQueryItem(name: "view_id", value: viewID)) }
        if let filter { items.append(URLQueryItem(name: "filter", value: filter.canonicalJSONString())) }
        if let sort { items.append(URLQueryItem(name: "sort", value: sort.parameter)) }
        if let search, !search.isEmpty { items.append(URLQueryItem(name: "q", value: search)) }
        return items
    }
}

extension JSONValue {
    /// Stable JSON (sorted keys) so equal filters build equal URLs and cache keys.
    func canonicalJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Data source seams (Dependency Inversion: the grid never sees HTTP)

/// Reads pages of rows. The live implementation wraps `GET /v1/lists/{id}/rows`.
public protocol GridRowFetching: Sendable {
    func fetchRows(query: GridQuery, offset: Int, limit: Int) async throws -> GridPage
}

/// Writes rows. The live implementation wraps PATCH / rows:batch / position.
public protocol GridRowWriting: Sendable {
    /// `PATCH …/rows/{rowId}` with `{changes, expect}` and `If-Match: W/"<version>"`.
    func patchRow(id: String, changes: [String: JSONValue], expect: [String: JSONValue], ifMatchVersion: Int) async throws -> GridRow
    /// `POST …/rows:batch` (≤ 500 rows, all-or-nothing, Idempotency-Key).
    func createRows(_ rows: [[String: JSONValue]]) async throws -> [GridRow]
    /// `PUT …/rows/{rowId}/position`.
    func moveRow(id: String, to placement: GridRowPlacement) async throws -> GridRow
}

/// What the table view consumes: a virtual, windowed row collection.
@MainActor
public protocol GridDataSource: AnyObject {
    /// Number of rows the table should show (exact, or a growing estimate when the server caps `total`).
    var rowCount: Int { get }
    /// The row if its page is cached; `nil` draws a placeholder.
    func row(at index: Int) -> GridRow?
    /// Called by the table as it scrolls; drives loading, prefetch, cancellation and eviction.
    func visibleRangeDidChange(_ range: Range<Int>)
    /// Single subscriber (the table) for row and count changes.
    var changeHandler: (@MainActor (GridDataSourceChange) -> Void)? { get set }
    /// False while `rowCount` is a lower bound (the server capped `total`).
    var isCountExact: Bool { get }
}

public extension GridDataSource {
    var isCountExact: Bool { true }
}

public enum GridDataSourceChange: Equatable, Sendable {
    case rows(IndexSet)
    case count(Int)
    case reset
}
