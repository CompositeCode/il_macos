import Foundation
import ILCore

/// Month or week in a calendar view (SPECIFICATION.md 8.6).
enum CalendarRange: String, CaseIterable, Identifiable, Sendable {
    case month, week

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Remembers Month or Week per calendar view on this Mac. `ViewConfig` has no key for it and rejects unknown
/// keys on write (A-41), so it can't be saved to the view.
struct CalendarRangeStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(listID: String, viewID: String?) -> String { "calendarRange.\(listID).\(viewID ?? "default")" }

    func range(listID: String, viewID: String?) -> CalendarRange {
        defaults.string(forKey: key(listID: listID, viewID: viewID)).flatMap(CalendarRange.init(rawValue:)) ?? .month
    }

    func set(_ range: CalendarRange, listID: String, viewID: String?) {
        defaults.set(range.rawValue, forKey: key(listID: listID, viewID: viewID))
    }
}

/// Where rows go in a week: date fields (and date-times dropped there) in the all-day lane, date-times in
/// the day's column at their time of day. Rows that overlap in time share the column side by side.
struct CalendarWeekLayout: Equatable {
    struct Timed: Identifiable, Equatable {
        var id: String { rowID }
        var rowID: String
        /// 0…6 from the first day of the week.
        var day: Int
        /// Minutes since midnight (local time).
        var minutes: Int
        /// Side-by-side placement among overlapping rows.
        var column: Int
        var columns: Int
    }

    /// How long a row is drawn (rows have a single date-time, no duration).
    static let blockMinutes = 30
    /// Drops snap to this many minutes.
    static let snapMinutes = 15

    /// Row IDs per day (0…6) in the all-day lane.
    var allDay: [Int: [String]] = [:]
    var timed: [Timed] = []

    init(rows: [RowItem], field: FieldItem, days: [Date], calendar: Calendar) {
        guard let first = days.first else { return }
        var byDay: [Int: [(id: String, minutes: Int)]] = [:]
        for row in rows {
            guard let date = FieldValueEditor.decodeDate(row.data[field.key], field.type) else { continue }
            let day = calendar.dateComponents([.day], from: calendar.startOfDay(for: first), to: calendar.startOfDay(for: date)).day ?? -1
            guard (0..<days.count).contains(day) else { continue }
            if field.type == "datetime" {
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                byDay[day, default: []].append((row.id, (parts.hour ?? 0) * 60 + (parts.minute ?? 0)))
            } else {
                allDay[day, default: []].append(row.id)
            }
        }
        for day in byDay.keys.sorted() {
            timed += Self.columns(for: byDay[day]!.sorted { ($0.minutes, $0.id) < ($1.minutes, $1.id) }, day: day)
        }
    }

    /// Greedy columns within clusters of overlapping rows.
    private static func columns(for items: [(id: String, minutes: Int)], day: Int) -> [Timed] {
        var result: [Timed] = []
        var cluster: [Timed] = []
        var clusterEnd = Int.min
        var columnEnds: [Int] = []
        func flush() {
            let count = max(columnEnds.count, 1)
            result += cluster.map { var item = $0; item.columns = count; return item }
            cluster = []
            columnEnds = []
        }
        for item in items {
            if item.minutes >= clusterEnd { flush() }
            let end = item.minutes + blockMinutes
            let column = columnEnds.firstIndex { $0 <= item.minutes } ?? columnEnds.count
            if column == columnEnds.count { columnEnds.append(end) } else { columnEnds[column] = end }
            cluster.append(Timed(rowID: item.id, day: day, minutes: item.minutes, column: column, columns: 1))
            clusterEnd = max(clusterEnd, end)
        }
        flush()
        return result
    }

    /// The seven days of the week containing `date` (from the calendar's first weekday).
    static func days(containing date: Date, calendar: Calendar) -> [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Minutes since midnight for a point in the time grid, snapped and kept inside the day.
    static func minutes(atY y: Double, hourHeight: Double) -> Int {
        let raw = Int((y / hourHeight * 60).rounded(.down))
        let snapped = (raw / snapMinutes) * snapMinutes
        return min(max(snapped, 0), 24 * 60 - snapMinutes)
    }

    /// The new value when a row is dropped on a day: a date field takes the day; a date-time takes the day and
    /// either the dropped time (`minutes`) or, from the all-day lane or the month grid, its old time of day.
    static func rescheduled(_ row: RowItem, field: FieldItem, to day: Date, minutes: Int?, calendar: Calendar) -> JSONValue {
        let start = calendar.startOfDay(for: day)
        guard field.type == "datetime" else { return FieldValueEditor.encodeDate(start, field.type) }
        var hour = 0, minute = 0, second = 0
        if let minutes {
            hour = minutes / 60
            minute = minutes % 60
        } else if let old = FieldValueEditor.decodeDate(row.data[field.key], field.type) {
            let parts = calendar.dateComponents([.hour, .minute, .second], from: old)
            hour = parts.hour ?? 0
            minute = parts.minute ?? 0
            second = parts.second ?? 0
        }
        let moved = calendar.date(bySettingHour: hour, minute: minute, second: second, of: start) ?? start
        return FieldValueEditor.encodeDate(moved, field.type)
    }
}
