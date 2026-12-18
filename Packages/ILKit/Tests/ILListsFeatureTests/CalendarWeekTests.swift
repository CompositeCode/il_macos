import Foundation
import Testing
@testable import ILCore
@testable import ILListsFeature

/// Calendar week view: placement by time of day, the all-day lane, overlaps, drop times and the Month/Week memory.
@MainActor
struct CalendarWeekTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2 // Monday
        return calendar
    }

    func field(_ type: String) -> FieldItem {
        FieldItem(["key": "when", "label": "When", "type": .string(type), "required": false, "hidden": false, "display_order": 0])
    }

    func row(_ id: String, _ value: String) -> RowItem {
        RowItem(id: id, data: ["when": .string(value)], version: 1, position: id)
    }

    func date(_ text: String) -> Date { ISO8601.date(text)! }

    @Test func weekStartsOnTheCalendarsFirstWeekday() {
        let days = CalendarWeekLayout.days(containing: date("2026-12-17T12:00:00Z"), calendar: calendar)
        #expect(days.count == 7)
        #expect(days.first == date("2026-12-14T00:00:00Z"))
        #expect(days.last == date("2026-12-20T00:00:00Z"))
    }

    @Test func dateTimesGoByTimeOfDayAndDatesToTheAllDayLane() {
        let days = CalendarWeekLayout.days(containing: date("2026-12-17T12:00:00Z"), calendar: calendar)
        let timed = CalendarWeekLayout(rows: [row("r_1", "2026-12-15T09:30:00Z"), row("r_2", "2026-12-22T09:00:00Z")],
                                       field: field("datetime"), days: days, calendar: calendar)
        #expect(timed.timed == [.init(rowID: "r_1", day: 1, minutes: 570, column: 0, columns: 1)], "next week's row is left out")
        #expect(timed.allDay.isEmpty)
        // Date fields are local days.
        var local = Calendar(identifier: .gregorian)
        local.firstWeekday = 2
        let localDays = CalendarWeekLayout.days(containing: FieldValueEditor.decodeDate("2026-12-17", "date")!, calendar: local)
        let dated = CalendarWeekLayout(rows: [row("r_3", "2026-12-20")], field: field("date"), days: localDays, calendar: local)
        #expect(dated.allDay == [6: ["r_3"]])
        #expect(dated.timed.isEmpty)
    }

    @Test func overlappingRowsShareTheColumn() {
        let days = CalendarWeekLayout.days(containing: date("2026-12-17T12:00:00Z"), calendar: calendar)
        let rows = [row("r_a", "2026-12-14T10:00:00Z"), row("r_b", "2026-12-14T10:15:00Z"),
                    row("r_c", "2026-12-14T10:30:00Z"), row("r_d", "2026-12-14T13:00:00Z")]
        let layout = CalendarWeekLayout(rows: rows, field: field("datetime"), days: days, calendar: calendar)
        let byID = Dictionary(uniqueKeysWithValues: layout.timed.map { ($0.rowID, $0) })
        #expect(byID["r_a"]?.column == 0)
        #expect(byID["r_b"]?.column == 1)
        #expect(byID["r_c"]?.column == 0, "a's block has ended, so c reuses its column")
        #expect(byID["r_a"]?.columns == 2)
        #expect(byID["r_d"]?.columns == 1)
    }

    @Test func dropsSnapToQuarterHoursWithinTheDay() {
        #expect(CalendarWeekLayout.minutes(atY: 0, hourHeight: 40) == 0)
        #expect(CalendarWeekLayout.minutes(atY: 40 * 9.6, hourHeight: 40) == 9 * 60 + 30)
        #expect(CalendarWeekLayout.minutes(atY: -10, hourHeight: 40) == 0)
        #expect(CalendarWeekLayout.minutes(atY: 40 * 30, hourHeight: 40) == 23 * 60 + 45)
    }

    @Test func reschedulingKeepsOrSetsTheTime() {
        let day = date("2026-12-18T00:00:00Z")
        let event = row("r_1", "2026-12-15T09:30:00Z")
        // Week grid: the dropped time.
        #expect(CalendarWeekLayout.rescheduled(event, field: field("datetime"), to: day, minutes: 14 * 60 + 15, calendar: calendar)
                == .string("2026-12-18T14:15:00Z"))
        // Month grid or all-day lane: the old time of day.
        #expect(CalendarWeekLayout.rescheduled(event, field: field("datetime"), to: day, minutes: nil, calendar: calendar)
                == .string("2026-12-18T09:30:00Z"))
        // A date field only takes the day.
        #expect(CalendarWeekLayout.rescheduled(row("r_2", "2026-12-01"), field: field("date"), to: day, minutes: 600, calendar: calendar)
                == FieldValueEditor.encodeDate(Calendar.current.startOfDay(for: day), "date"))
    }

    @Test func monthOrWeekIsRememberedPerView() throws {
        let defaults = try #require(UserDefaults(suiteName: "CalendarWeekTests-\(UUID().uuidString)"))
        let store = CalendarRangeStore(defaults: defaults)
        #expect(store.range(listID: "l_1", viewID: "lv_1") == .month)
        store.set(.week, listID: "l_1", viewID: "lv_1")
        #expect(store.range(listID: "l_1", viewID: "lv_1") == .week)
        #expect(store.range(listID: "l_1", viewID: "lv_2") == .month)
    }
}
