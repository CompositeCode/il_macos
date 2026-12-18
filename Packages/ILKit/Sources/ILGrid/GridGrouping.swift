import Foundation
import ILCore

/// Table grouping (SPECIFICATION.md 8.6): rows stay in the server's single-key sort (by the group field), and
/// the grid draws a header row where the group value changes.
public struct GridGrouping: Hashable, Sendable {
    /// The field rows are grouped by (it needn't be a visible column).
    public var field: GridField

    public init(field: GridField) {
        self.field = field
    }

    /// A stable key for a row's group value; `""` is "no value" (missing, null, empty string or array).
    public func key(of row: GridRow) -> String {
        Self.key(for: row.data[field.key])
    }

    public static func key(for value: JSONValue?) -> String {
        switch value {
        case .none, .null?: return ""
        case .string(let text)?: return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "s:" + text
        case .number(let number)?: return "n:" + CellValueCodec.formatNumber(number)
        case .bool(let flag)?: return flag ? "b:1" : "b:0"
        case .array(let items)?: return items.isEmpty ? "" : "j:" + JSONValue.array(items).canonicalJSONString()
        case .object?: return "j:" + (value?.canonicalJSONString() ?? "")
        }
    }
}

/// One group header row: the group's value and how many rows it has.
public struct GridGroupHeader: Hashable, Sendable {
    /// `GridGrouping.key(for:)` of the group's value.
    public var key: String
    /// Index (in the data source) of the group's first known row.
    public var dataIndex: Int
    /// Rows known to be in the group: exact when the rows on both edges are loaded.
    public var count: Int
    public var isCountExact: Bool
    public var isCollapsed: Bool

    /// "12" or "12+" (more rows may follow that haven't loaded yet).
    public var countText: String { isCountExact ? "\(count)" : "\(count)+" }
}

/// What a table row shows when grouped.
public enum GridDisplayItem: Hashable, Sendable {
    case header(GridGroupHeader)
    case row(Int)
}

/// Maps table rows to group headers and data rows, derived from the rows loaded so far.
///
/// The server sorts by the group field, so a group's rows are contiguous. A header goes before the first
/// known row whose group value differs from the last known value above it, so a group spanning pages (or with
/// an unloaded gap) never gets a second header. Rows that haven't loaded are shown as placeholders where they
/// are; once they load, a header can move up to the true start of its group. A collapsed group hides the rows
/// known to be in it (its first through its last known row); rows past that stay visible until they load.
public struct GridGroupLayout: Equatable, Sendable {
    enum Run: Equatable, Sendable {
        case header(GridGroupHeader)
        case rows(Range<Int>)

        var length: Int {
            switch self {
            case .header: 1
            case .rows(let range): range.count
            }
        }
    }

    private(set) var runs: [Run] = []
    /// Display index at which each run starts.
    private var starts: [Int] = []
    public private(set) var count = 0
    public private(set) var headers: [GridGroupHeader] = []

    /// - Parameters:
    ///   - keys: the group key of each data row, `nil` where the row hasn't loaded (count = the data row count).
    ///   - isCountExact: whether the data source's row count is exact (the last group's count can be exact then).
    ///   - collapsed: keys of collapsed groups.
    public init(keys: [String?], isCountExact: Bool, collapsed: Set<String> = []) {
        let total = keys.count
        // Pass 1: headers, and the last known row of each group.
        var boundaries: [(index: Int, key: String)] = []
        var lastSame: [Int] = []
        var lastKnown: String?
        for index in 0..<total {
            guard let key = keys[index] else { continue }
            if key != lastKnown {
                boundaries.append((index, key))
                lastSame.append(index)
                lastKnown = key
            } else {
                lastSame[lastSame.count - 1] = index
            }
        }
        // Pass 2: runs.
        var runs: [Run] = []
        var headers: [GridGroupHeader] = []
        func appendRows(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            if case .rows(let previous)? = runs.last, previous.upperBound == range.lowerBound {
                runs[runs.count - 1] = .rows(previous.lowerBound..<range.upperBound)
            } else {
                runs.append(.rows(range))
            }
        }
        appendRows(0..<(boundaries.first?.index ?? total))
        for (offset, boundary) in boundaries.enumerated() {
            let next = offset + 1 < boundaries.count ? boundaries[offset + 1].index : total
            let last = lastSame[offset]
            let exact = offset + 1 < boundaries.count ? last + 1 == next : (last + 1 == total && isCountExact)
            let header = GridGroupHeader(key: boundary.key, dataIndex: boundary.index, count: last - boundary.index + 1,
                                         isCountExact: exact, isCollapsed: collapsed.contains(boundary.key))
            headers.append(header)
            runs.append(.header(header))
            appendRows((header.isCollapsed ? last + 1 : boundary.index)..<next)
        }
        self.runs = runs
        self.headers = headers
        var start = 0
        starts = runs.map { run in
            defer { start += run.length }
            return start
        }
        count = start
    }

    /// The run containing a display index (binary search).
    private func runIndex(containing displayIndex: Int) -> Int? {
        guard displayIndex >= 0, displayIndex < count else { return nil }
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= displayIndex { low = mid } else { high = mid - 1 }
        }
        return low
    }

    public func item(at displayIndex: Int) -> GridDisplayItem? {
        guard let run = runIndex(containing: displayIndex) else { return nil }
        switch runs[run] {
        case .header(let header): return .header(header)
        case .rows(let range): return .row(range.lowerBound + displayIndex - starts[run])
        }
    }

    public func dataIndex(atDisplay displayIndex: Int) -> Int? {
        if case .row(let index)? = item(at: displayIndex) { return index }
        return nil
    }

    public func isHeader(_ displayIndex: Int) -> Bool {
        if case .header? = item(at: displayIndex) { return true }
        return false
    }

    /// Where a data row is shown; `nil` when it's in a collapsed group.
    public func displayIndex(ofData dataIndex: Int) -> Int? {
        var low = 0, high = runs.count - 1
        while low <= high {
            let mid = (low + high) / 2
            switch runs[mid] {
            case .header(let header):
                // Headers sit before their group's first known row; compare by that row.
                if dataIndex < header.dataIndex { high = mid - 1 } else { low = mid + 1 }
            case .rows(let range):
                if range.contains(dataIndex) { return starts[mid] + dataIndex - range.lowerBound }
                if dataIndex < range.lowerBound { high = mid - 1 } else { low = mid + 1 }
            }
        }
        return nil
    }

    /// Display index of a group's header.
    public func displayIndex(ofHeader key: String) -> Int? {
        for (index, run) in runs.enumerated() {
            if case .header(let header) = run, header.key == key { return starts[index] }
        }
        return nil
    }

    /// The data rows a display range covers (headers count as their group's first row), for paging.
    public func dataRange(forDisplay range: Range<Int>) -> Range<Int> {
        var lower = Int.max, upper = Int.min
        for displayIndex in range {
            let dataIndex: Int?
            switch item(at: displayIndex) {
            case .header(let header)?: dataIndex = header.dataIndex
            case .row(let index)?: dataIndex = index
            case nil: dataIndex = nil
            }
            guard let dataIndex else { continue }
            lower = min(lower, dataIndex)
            upper = max(upper, dataIndex)
        }
        return lower <= upper ? lower..<(upper + 1) : 0..<0
    }

    /// True when this layout is `old` with more rows at the end only (the table can just grow).
    public func extendsTail(of old: GridGroupLayout) -> Bool {
        guard count >= old.count, runs.count == old.runs.count, !runs.isEmpty else { return runs.isEmpty && old.runs.isEmpty }
        guard runs.dropLast() == old.runs.dropLast() else { return false }
        if case .rows(let new)? = runs.last, case .rows(let previous)? = old.runs.last {
            return new.lowerBound == previous.lowerBound
        }
        return false
    }

    /// Data indexes of the rows among some display indexes (headers dropped).
    public func dataIndexes(forDisplay indexes: IndexSet) -> IndexSet {
        IndexSet(indexes.compactMap(dataIndex(atDisplay:)))
    }
}
