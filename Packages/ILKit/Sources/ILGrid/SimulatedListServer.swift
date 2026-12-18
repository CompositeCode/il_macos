import Foundation
import ILCore

/// An in-memory stand-in for the rows API, for the S-2 spike and tests: offset paging with a
/// per-request latency, `RuleGroup` filtering, single-key sort (ties on id, empties last ascending),
/// `If-Match` + `expect` merge rules with 409 conflicts, batch create and position moves.
public actor SimulatedListServer: GridRowFetching, GridRowWriting {
    public struct Stats: Sendable, Equatable {
        public var fetches = 0
        public var cancelledFetches = 0
        public var patches = 0
        public var conflicts = 0
    }

    public nonisolated let fields: [GridField]
    private var rows: [GridRow]
    private let latency: ClosedRange<Double>
    private let writeLatency: ClosedRange<Double>
    private let totalCap: Int?
    private var orderCache: [GridQuery: [Int]] = [:]
    private var rng: SplitMix64
    private var nextID: Int
    public private(set) var stats = Stats()

    /// - Parameters:
    ///   - latency: seconds per page request (uniform).
    ///   - totalCap: cap applied to `page.total` (the contract caps it at 10,000); `nil` reports exact totals.
    public init(fields: [GridField] = SimulatedListServer.demoFields, rowCount: Int = 50_000,
                latency: ClosedRange<Double> = 0.030...0.080, writeLatency: ClosedRange<Double> = 0.040...0.090,
                totalCap: Int? = nil, seed: UInt64 = 42) {
        self.fields = fields
        self.latency = latency
        self.writeLatency = writeLatency
        self.totalCap = totalCap
        var rng = SplitMix64(seed: seed)
        self.rows = (0..<rowCount).map { Self.makeRow(index: $0, fields: fields, rng: &rng) }
        self.rng = rng
        self.nextID = rowCount
    }

    // MARK: Reads

    public func fetchRows(query: GridQuery, offset: Int, limit: Int) async throws -> GridPage {
        try await sleep(latency)
        stats.fetches += 1
        let order = ordered(for: query)
        let limit = min(max(limit, 1), GridQuery.maxPageSize)
        let start = min(max(offset, 0), order.count)
        let end = min(start + limit, order.count)
        let total = totalCap.map { min(order.count, $0) } ?? order.count
        return GridPage(rows: order[start..<end].map { rows[$0] }, offset: start, total: total,
                        hasMore: end < order.count, nextCursor: end < order.count ? "o\(end)" : nil)
    }

    public func row(id: String) -> GridRow? { rows.first { $0.id == id } }
    public var count: Int { rows.count }

    // MARK: Writes

    public func patchRow(id: String, changes: [String: JSONValue], expect: [String: JSONValue], ifMatchVersion: Int) async throws -> GridRow {
        try await sleep(writeLatency)
        stats.patches += 1
        guard let index = rows.firstIndex(where: { $0.id == id }) else { throw GridWriteError.notFound }
        var row = rows[index]
        if row.version != ifMatchVersion {
            // Stale If-Match still succeeds when every changed key is unchanged on the server or matches `expect`.
            let conflicts = changes.compactMap { key, mine -> GridConflict? in
                let theirs = row.data[key] ?? .null
                if theirs == mine { return nil }
                if let base = expect[key], base == theirs { return nil }
                return GridConflict(key: key, base: expect[key], mine: mine, theirs: theirs)
            }
            if !conflicts.isEmpty {
                stats.conflicts += 1
                throw GridWriteError.versionConflict(conflicts: conflicts.sorted { $0.key < $1.key }, current: row)
            }
        }
        for (key, value) in changes { row[key] = value }
        row.version += 1
        rows[index] = row
        orderCache.removeAll()
        return row
    }

    public func createRows(_ newRows: [[String: JSONValue]]) async throws -> [GridRow] {
        try await sleep(writeLatency)
        guard !newRows.isEmpty, newRows.count <= GridPastePlanner.batchLimit else {
            throw GridWriteError.validationFailed(["rows": "Send 1 to 500 rows."])
        }
        let created = newRows.map { data -> GridRow in
            nextID += 1
            return GridRow(id: Self.rowID(nextID), version: 1, position: Self.position(nextID), data: data.filter { !$0.value.isNull })
        }
        rows.append(contentsOf: created)
        orderCache.removeAll()
        return created
    }

    public func moveRow(id: String, to placement: GridRowPlacement) async throws -> GridRow {
        try await sleep(writeLatency)
        guard let from = rows.firstIndex(where: { $0.id == id }) else { throw GridWriteError.notFound }
        var row = rows.remove(at: from)
        let anchorID: String
        let after: Bool
        switch placement {
        case .after(let rowID): anchorID = rowID; after = true
        case .before(let rowID): anchorID = rowID; after = false
        }
        guard let anchor = rows.firstIndex(where: { $0.id == anchorID }) else {
            rows.insert(row, at: from)
            throw GridWriteError.notFound
        }
        let target = after ? anchor + 1 : anchor
        // Fractional index between the neighbours.
        let lower = target > 0 ? rows[target - 1].position : ""
        let upper = target < rows.count ? rows[target].position : "~"
        row.position = Self.midpoint(lower, upper)
        row.version += 1
        rows.insert(row, at: target)
        orderCache.removeAll()
        return row
    }

    /// Another person's edit (bumps the version) for conflict demos and tests.
    @discardableResult
    public func simulateRemoteEdit(rowID: String, key: String, value: JSONValue) -> GridRow? {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return nil }
        rows[index][key] = value
        rows[index].version += 1
        orderCache.removeAll()
        return rows[index]
    }

    // MARK: Ordering

    private func ordered(for query: GridQuery) -> [Int] {
        if let cached = orderCache[query] { return cached }
        var indices = Array(rows.indices)
        if let filter = query.filter { indices = indices.filter { RuleEvaluator.matches(rows[$0].data, group: filter) } }
        if let search = query.search?.lowercased(), !search.isEmpty {
            indices = indices.filter { rows[$0].data.values.contains { CellValueCodec.display($0, for: GridField(key: "", label: "", type: .text)).lowercased().contains(search) } }
        }
        if let sort = query.sort, sort.key != "position" {
            let ascending = sort.direction == .ascending
            // Precompute comparable keys once (a database index, in effect).
            let keys = Dictionary(uniqueKeysWithValues: indices.map { ($0, SortKey(rows[$0].data[sort.key])) })
            indices.sort { a, b in
                let lhs = keys[a]!, rhs = keys[b]!
                if lhs == rhs { return a < b }             // ties: generation order (stands in for row id)
                if lhs == .empty { return !ascending }       // empties last ascending
                if rhs == .empty { return ascending }
                return (lhs < rhs) == ascending
            }
        }
        orderCache[query] = indices
        return indices
    }

    private func sleep(_ range: ClosedRange<Double>) async throws {
        let seconds = range.lowerBound == range.upperBound ? range.lowerBound : Double.random(in: range, using: &rng)
        guard seconds > 0 else { return }
        do {
            try await Task.sleep(for: .seconds(seconds))
        } catch {
            stats.cancelledFetches += 1
            throw error
        }
    }

    // MARK: Data generation

    public static let demoFields: [GridField] = [
        GridField(key: "title", label: "Title", type: .text, width: 220),
        GridField(key: "status", label: "Status", type: .select, options: ["todo", "doing", "review", "done"].map { GridFieldOption(value: $0) }, width: 100),
        GridField(key: "priority", label: "Priority", type: .priority, width: 90),
        GridField(key: "done", label: "Done", type: .boolean, width: 50),
        GridField(key: "due", label: "Due", type: .date, width: 110),
        GridField(key: "qty", label: "Qty", type: .number, width: 70),
        GridField(key: "amount", label: "Amount", type: .currency, currencyCode: "USD", width: 100),
        GridField(key: "rating", label: "Rating", type: .rating, width: 90),
        GridField(key: "email", label: "Email", type: .email, width: 180),
        GridField(key: "owner", label: "Owner", type: .user, width: 120),
        GridField(key: "notes", label: "Notes", type: .textarea, width: 240),
        GridField(key: "where", label: "Location", type: .location, width: 130),
    ]

    private static let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet",
                                "kilo", "lima", "mike", "november", "oscar", "papa", "quebec", "romeo", "sierra", "tango"]

    static func rowID(_ n: Int) -> String { "r_0" + String(format: "%025d", n) }
    static func position(_ n: Int) -> String { "a" + String(format: "%08d", n) }

    static func midpoint(_ lower: String, _ upper: String) -> String {
        // Good enough for the simulation: append a midpoint digit (real fractional indexing lives server-side).
        lower.isEmpty ? String(upper.dropLast()) + "0" : lower + "5"
    }

    static func makeRow(index: Int, fields: [GridField], rng: inout SplitMix64) -> GridRow {
        var data: [String: JSONValue] = [:]
        for field in fields {
            if rng.next() % 10 == 0 { continue } // ~10 % empty cells
            switch field.type {
            case .text: data[field.key] = .string("\(words[Int(rng.next() % 20)].capitalized) \(words[Int(rng.next() % 20)]) #\(index + 1)")
            case .textarea: data[field.key] = .string((0..<Int(3 + rng.next() % 12)).map { _ in words[Int(rng.next() % 20)] }.joined(separator: " "))
            case .select, .priority: data[field.key] = .string(field.options[Int(rng.next() % UInt64(field.options.count))].value)
            case .boolean: data[field.key] = .bool(rng.next() % 2 == 0)
            case .date: data[field.key] = .string(Formatters.isoDate.string(from: Date(timeIntervalSince1970: 1_767_225_600 + Double(rng.next() % 730) * 86_400)))
            case .number: data[field.key] = .number(Double(rng.next() % 1000))
            case .currency: data[field.key] = .number(Double(rng.next() % 1_000_000) / 100)
            case .rating: data[field.key] = .number(Double(rng.next() % UInt64(field.ratingMax + 1)))
            case .email: data[field.key] = .string("\(words[Int(rng.next() % 20)])\(index)@example.com")
            case .user: data[field.key] = .string("u_0" + String(format: "%025d", Int(rng.next() % 50)))
            case .location: data[field.key] = ["lat": .number(Double(Int(rng.next() % 180)) - 90), "lng": .number(Double(Int(rng.next() % 360)) - 180)]
            default: data[field.key] = .string("\(field.key) \(index)")
            }
        }
        return GridRow(id: rowID(index), version: 1, position: position(index), data: data)
    }
}

/// A comparable projection of a cell value for sorting.
enum SortKey: Comparable {
    case number(Double)
    case text(String)
    case empty

    init(_ value: JSONValue?) {
        switch value {
        case .number(let number)?: self = .number(number)
        case .bool(let flag)?: self = .number(flag ? 1 : 0)
        case .string(let text)?: self = .text(text.lowercased())
        case nil, .null?: self = .empty
        case let other?: self = .text(other.jsonString())
        }
    }
}

/// Deterministic generator so measurements are repeatable.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Client-side `RuleGroup` evaluation (also what local validation of visibility rules will need).
enum RuleEvaluator {
    static func matches(_ data: [String: JSONValue], group: JSONValue) -> Bool {
        if let all = group["all"]?.arrayValue { return all.allSatisfy { node(data, $0) } }
        if let any = group["any"]?.arrayValue { return any.contains { node(data, $0) } }
        return true
    }

    private static func node(_ data: [String: JSONValue], _ node: JSONValue) -> Bool {
        if node["all"] != nil || node["any"] != nil { return matches(data, group: node) }
        guard let key = node["field"]?.stringValue, let op = node["op"]?.stringValue else { return false }
        let value = data[key]
        let operand = node["value"]
        let isEmpty = value == nil || value == .null || value == .string("") || value == .array([])
        switch op {
        case "empty": return isEmpty
        case "not_empty": return !isEmpty
        case "eq": return value == operand
        case "neq": return value != operand
        case "in": return operand?.arrayValue?.contains { $0 == value } ?? false
        case "nin": return !(operand?.arrayValue?.contains { $0 == value } ?? false)
        case "contains", "not_contains":
            let found: Bool
            if case .array(let items)? = value, let operand { found = items.contains(operand) }
            else if let text = value?.stringValue, let needle = operand?.stringValue { found = text.localizedCaseInsensitiveContains(needle) }
            else { found = false }
            return op == "contains" ? found : !found
        case "gt", "gte", "lt", "lte":
            guard let value, let operand, !isEmpty else { return false }
            if value == operand { return op == "gte" || op == "lte" }
            return (op.hasPrefix("lt")) == less(value, operand)
        default: return false
        }
    }

    static func less(_ lhs: JSONValue, _ rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case let (.number(l), .number(r)): l < r
        case let (.string(l), .string(r)): l.compare(r, options: [.caseInsensitive, .numeric]) == .orderedAscending
        case let (.bool(l), .bool(r)): !l && r
        default: lhs.jsonString() < rhs.jsonString()
        }
    }
}
