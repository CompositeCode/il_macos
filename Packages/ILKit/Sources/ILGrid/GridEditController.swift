import Foundation
import ILCore
import Observation
import OSLog

private let logger = Logger(subsystem: "app.interlinedlist.mac", category: "GridEditing")

/// A 409 handed to the UI (the **Resolve edit conflict** sheet, SPECIFICATION.md 8.5).
public struct GridEditConflict: Identifiable, Equatable, Sendable {
    public var id: String { rowID + ":\(current.version)" }
    public var rowID: String
    public var conflicts: [GridConflict]
    /// The row as the server has it now (`details.current`); the cache already shows this.
    public var current: GridRow
    /// What the person tried to change.
    public var attempted: [String: JSONValue]

    public init(rowID: String, conflicts: [GridConflict], current: GridRow, attempted: [String: JSONValue]) {
        self.rowID = rowID
        self.conflicts = conflicts
        self.current = current
        self.attempted = attempted
    }
}

public enum GridEditOutcome: Equatable, Sendable {
    case unchanged
    case saved(GridRow)
    case conflict(GridEditConflict)
    case failed(String)
    case notLoaded
}

public enum GridConflictChoice: Equatable, Sendable {
    case keepMine
    case takeTheirs
    case merged(JSONValue)
}

public enum GridMoveDirection: Sendable { case up, down }

/// Applies edits optimistically to the cache, sends them with `If-Match` + `expect`, and reconciles:
/// success → server row; 409 → server's current row + `onConflict`; other errors → revert + `onError`.
@MainActor
@Observable
public final class GridEditController {
    @ObservationIgnored private let cache: PagedRowCache
    @ObservationIgnored private let writer: any GridRowWriting
    @ObservationIgnored public var onConflict: (@MainActor (GridEditConflict) -> Void)?
    @ObservationIgnored public var onError: (@MainActor (String) -> Void)?

    public private(set) var pendingCount = 0
    /// Last server round-trip for an edit, for the status bar and the benchmark.
    public private(set) var lastRoundTrip: Duration?

    public init(cache: PagedRowCache, writer: any GridRowWriting) {
        self.cache = cache
        self.writer = writer
    }

    // MARK: Cell edits

    @discardableResult
    public func commit(rowIndex: Int, key: String, value: JSONValue) async -> GridEditOutcome {
        guard let original = cache.row(at: rowIndex) else { return .notLoaded }
        return await send(original: original, changes: [key: value])
    }

    @discardableResult
    public func commit(rowID: String, changes: [String: JSONValue]) async -> GridEditOutcome {
        guard let index = cache.index(ofRowID: rowID), let original = cache.row(at: index) else { return .notLoaded }
        return await send(original: original, changes: changes)
    }

    private func send(original: GridRow, changes rawChanges: [String: JSONValue], expectOverride: [String: JSONValue]? = nil) async -> GridEditOutcome {
        let changes = rawChanges.filter { (original.data[$0.key] ?? .null) != $0.value }
        guard !changes.isEmpty else { return .unchanged }
        let expect = expectOverride ?? Dictionary(uniqueKeysWithValues: changes.keys.map { ($0, original.data[$0] ?? .null) })

        // Optimistic: show the new values at once.
        var optimistic = original
        for (key, value) in changes { optimistic[key] = value }
        cache.replace(optimistic)

        pendingCount += 1
        defer { pendingCount -= 1 }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let saved = try await writer.patchRow(id: original.id, changes: changes, expect: expect, ifMatchVersion: original.version)
            lastRoundTrip = clock.now - start
            cache.replace(saved)
            return .saved(saved)
        } catch let GridWriteError.versionConflict(conflicts, current) {
            lastRoundTrip = clock.now - start
            cache.replace(current)
            let conflict = GridEditConflict(rowID: original.id, conflicts: conflicts, current: current, attempted: changes)
            logger.info("Edit conflict on \(original.id, privacy: .public): \(conflicts.count) keys")
            onConflict?(conflict)
            return .conflict(conflict)
        } catch {
            cache.replace(original)
            let message = (error as? GridWriteError).map(Self.message) ?? ILError.from(error).message
            onError?(message)
            return .failed(message)
        }
    }

    /// Re-sends after the person chose per key; `expect` is the server's value so it merges cleanly
    /// unless the row moved on again (another 409).
    @discardableResult
    public func resolve(_ conflict: GridEditConflict, choices: [String: GridConflictChoice]) async -> GridEditOutcome {
        var changes: [String: JSONValue] = [:]
        var expect: [String: JSONValue] = [:]
        for item in conflict.conflicts {
            let choice = choices[item.key] ?? .takeTheirs
            switch choice {
            case .takeTheirs: continue
            case .keepMine: changes[item.key] = item.mine ?? .null
            case .merged(let value): changes[item.key] = value
            }
            expect[item.key] = item.theirs ?? .null
        }
        // Keys that didn't conflict were not applied by the failed PATCH; send them again too.
        for (key, value) in conflict.attempted where !conflict.conflicts.contains(where: { $0.key == key }) {
            changes[key] = value
            expect[key] = conflict.current.data[key] ?? .null
        }
        guard !changes.isEmpty else { return .unchanged }
        return await send(original: conflict.current, changes: changes, expectOverride: expect)
    }

    // MARK: Paste

    public struct PasteResult: Equatable, Sendable {
        public var saved = 0
        public var conflicts: [GridEditConflict] = []
        public var failures: [String] = []
        public var created = 0
    }

    /// Runs a valid plan: PATCH per changed existing row (the API has no batch update), then
    /// `rows:batch` per ≤ 500 new rows. Existing-row PATCHes run with bounded concurrency.
    public func apply(_ plan: GridPastePlan, maxConcurrentPatches: Int = 6) async -> PasteResult {
        var result = PasteResult()
        guard plan.isValid else {
            result.failures = plan.errors.map(\.message)
            return result
        }
        // Bounded concurrency: one chunk of PATCHes at a time.
        for start in stride(from: 0, to: plan.updates.count, by: max(maxConcurrentPatches, 1)) {
            let chunk = plan.updates[start..<min(start + max(maxConcurrentPatches, 1), plan.updates.count)]
            let tasks = chunk.map { update in Task { await self.commit(rowID: update.rowID, changes: update.changes) } }
            for task in tasks {
                switch await task.value {
                case .saved, .unchanged: result.saved += 1
                case .conflict(let conflict): result.conflicts.append(conflict)
                case .failed(let message): result.failures.append(message)
                case .notLoaded: result.failures.append("Row not loaded")
                }
            }
        }
        for batch in plan.newRowBatches {
            do {
                let created = try await writer.createRows(batch)
                result.created += created.count
            } catch {
                result.failures.append((error as? GridWriteError).map(Self.message) ?? ILError.from(error).message)
                break
            }
        }
        if result.created > 0 { cache.appendCount(result.created) }
        return result
    }

    // MARK: Moves (Alt+↑ / Alt+↓)

    /// Moves a row one place with `before_id` / `after_id` of its neighbour; swaps locally once acknowledged.
    @discardableResult
    public func move(rowIndex: Int, _ direction: GridMoveDirection) async -> Bool {
        let neighbourIndex = direction == .up ? rowIndex - 1 : rowIndex + 1
        guard neighbourIndex >= 0, neighbourIndex < cache.rowCount,
              let row = cache.row(at: rowIndex), let neighbour = cache.row(at: neighbourIndex) else { return false }
        let placement: GridRowPlacement = direction == .up ? .before(rowID: neighbour.id) : .after(rowID: neighbour.id)
        do {
            let moved = try await writer.moveRow(id: row.id, to: placement)
            cache.swapRows(rowIndex, neighbourIndex)
            cache.replace(moved)
            return true
        } catch {
            onError?((error as? GridWriteError).map(Self.message) ?? ILError.from(error).message)
            return false
        }
    }

    static func message(_ error: GridWriteError) -> String {
        switch error {
        case .versionConflict: "Someone else changed this row."
        case .validationFailed(let fields): fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        case .notFound: "This row was deleted."
        case .other(let message): message
        }
    }
}
