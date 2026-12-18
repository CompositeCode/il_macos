import Foundation
import ILMock
import Testing
@testable import ILCore
@testable import ILGrid
@testable import ILListsFeature

/// Signs in against an in-process mock API (state is per `MockInterlinedList`).
@MainActor
func signedIn(_ mock: MockInterlinedList, _ email: String = MockAccounts.ada) async throws -> Session {
    let manager = AccountManager(environment: mock.environment())
    _ = try await manager.signIn(email: email, password: MockAccounts.password)
    return try #require(manager.active)
}

@MainActor
func readingLog(_ session: Session) async throws -> ListItem {
    let summary = try #require(try await session.lists.lists().first { $0.title == "Reading log" })
    return try await session.lists.list(summary.id)
}

/// Waits (up to `timeout`) for a condition that async work makes true.
@MainActor
func eventually(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// Paging without the debounce, so tests don't wait.
var immediatePaging: PagedRowCache.Configuration {
    var configuration = PagedRowCache.Configuration()
    configuration.requestDelay = .zero
    return configuration
}

/// A large list behind the rows API: numbered offsets up to 10,000, opaque cursors, a total capped at 10,000.
final class LargeListAPI: ListRowsAPI, @unchecked Sendable {
    struct Request: Equatable { var offset: Int?; var cursor: String?; var limit: Int }

    let total: Int
    private let lock = NSLock()
    private var log: [Request] = []

    init(total: Int) { self.total = total }

    var requests: [Request] { lock.withLock { log } }
    func resetLog() { lock.withLock { log = [] } }

    static func row(_ index: Int) -> RowItem {
        RowItem(id: "r_\(index)", data: ["n": .number(Double(index))], version: 1, position: String(format: "%08d", index))
    }

    func rowsPage(_ id: String, viewID: String?, filter: JSONValue?, sort: String?, search: String?,
                  offset: Int?, cursor: String?, limit: Int, includeTotal: Bool) async throws -> RowsPage {
        lock.withLock { log.append(Request(offset: offset, cursor: cursor, limit: limit)) }
        if let offset, offset > 10_000 {
            throw ILError(kind: .api(status: 422, code: "validation_failed"), message: "offset must be 10000 or less.")
        }
        // Cursors are opaque to the client; here they encode the next row in base 36.
        let start = cursor.map { Int(String($0.dropFirst(4)), radix: 36) ?? 0 } ?? offset ?? 0
        let end = min(start + limit, total)
        let rows = (start..<max(start, end)).map(Self.row)
        let more = end < total
        return RowsPage(rows: rows, total: includeTotal ? min(total, 10_000) : nil, hasMore: more,
                        nextCursor: more ? "cur_" + String(end, radix: 36) : nil)
    }

    func row(_ listID: String, rowID: String) async throws -> RowItem { Self.row(Int(rowID.dropFirst(2)) ?? 0) }

    func patchRow(_ listID: String, rowID: String, version: Int, changes: [String: JSONValue],
                  expect: [String: JSONValue]) async throws -> RowSaveResult {
        var row = Self.row(Int(rowID.dropFirst(2)) ?? 0)
        for (key, value) in changes { row.data[key] = value }
        row.version = version + 1
        return .saved(row)
    }

    func batchAddRows(_ id: String, rows: [[String: JSONValue]], idempotencyKey: String) async throws -> [RowItem] { [] }

    func moveRow(_ listID: String, rowID: String, version: Int?, after: String?, before: String?) async throws -> RowItem {
        Self.row(Int(rowID.dropFirst(2)) ?? 0)
    }

    func deleteRows(_ listID: String, ids: [String]) async throws -> [String] { ids }
    func restoreRow(_ listID: String, rowID: String) async throws -> RowItem { Self.row(Int(rowID.dropFirst(2)) ?? 0) }
}
