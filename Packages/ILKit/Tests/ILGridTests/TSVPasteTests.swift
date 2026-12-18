import Foundation
import ILCore
import Testing
@testable import ILGrid

struct TSVTests {
    @Test func parsesTabsAndLineEndings() {
        #expect(TSV.parse("a\tb\nc\td") == [["a", "b"], ["c", "d"]])
        #expect(TSV.parse("a\tb\r\nc\td\r\n") == [["a", "b"], ["c", "d"]])
        #expect(TSV.parse("a\tb\n") == [["a", "b"]])
        #expect(TSV.parse("a\t\tc") == [["a", "", "c"]])
        #expect(TSV.parse("a\t") == [["a", ""]])
        #expect(TSV.parse("") == [])
        #expect(TSV.parse("single") == [["single"]])
    }

    @Test func parsesQuotedCellsFromSpreadsheets() {
        // Excel/Numbers quote cells with tabs, newlines or quotes and double the quotes.
        let text = "\"line one\nline two\"\t\"has\ttab\"\t\"say \"\"hi\"\"\"\nplain\t\"\"\tx"
        #expect(TSV.parse(text) == [["line one\nline two", "has\ttab", "say \"hi\""], ["plain", "", "x"]])
        // A quote in the middle of an unquoted cell is literal.
        #expect(TSV.parse("5\" disk\tok") == [["5\" disk", "ok"]])
    }

    @Test func encodeRoundTrips() {
        let rows = [["a", "tab\there", "quote \"q\""], ["multi\nline", "", "z"]]
        #expect(TSV.parse(TSV.encode(rows)) == rows)
        #expect(TSV.encode([["a", "b"]]) == "a\tb")
    }
}

struct CellValueCodecTests {
    let status = GridField(key: "status", label: "Status", type: .select,
                           options: [GridFieldOption(value: "in_progress", label: "In progress"), GridFieldOption(value: "done")])

    @Test(arguments: [("TRUE", true), ("yes", true), ("x", true), ("✓", true), ("FALSE", false), ("0", false), ("no", false)])
    func booleans(text: String, expected: Bool) throws {
        #expect(try CellValueCodec.parse(text, for: GridField(key: "b", label: "B", type: .boolean)).get() == .bool(expected))
    }

    @Test func numbersFromSpreadsheets() throws {
        let amount = GridField(key: "a", label: "A", type: .currency)
        #expect(try CellValueCodec.parse("$1,234.50", for: amount).get() == .number(1234.5))
        #expect(try CellValueCodec.parse("(12)", for: amount).get() == .number(-12))
        #expect((try? CellValueCodec.parse("abc", for: amount).get()) == nil)
        #expect((try? CellValueCodec.parse("1.5", for: GridField(key: "d", label: "D", type: .duration)).get()) == nil)
    }

    @Test func selectsMatchValueOrLabel() throws {
        #expect(try CellValueCodec.parse("In progress", for: status).get() == .string("in_progress"))
        #expect(try CellValueCodec.parse("DONE", for: status).get() == .string("done"))
        #expect((try? CellValueCodec.parse("blocked", for: status).get()) == nil)
        let tags = GridField(key: "t", label: "T", type: .multiselect, options: status.options)
        #expect(try CellValueCodec.parse("done, In progress, done", for: tags).get() == .array(["done", "in_progress"]))
    }

    @Test func datesRatingsAndLocations() throws {
        #expect(try CellValueCodec.parse("12/17/2026", for: GridField(key: "d", label: "D", type: .date)).get() == .string("2026-12-17"))
        #expect(try CellValueCodec.parse("2026-01-02", for: GridField(key: "d", label: "D", type: .date)).get() == .string("2026-01-02"))
        let rating = GridField(key: "r", label: "R", type: .rating)
        #expect(try CellValueCodec.parse("★★★", for: rating).get() == .number(3))
        #expect((try? CellValueCodec.parse("6", for: rating).get()) == nil)
        #expect(try CellValueCodec.parse("47.6, -122.3", for: GridField(key: "l", label: "L", type: .location)).get()
                == ["lat": 47.6, "lng": -122.3])
        #expect(try CellValueCodec.parse("", for: rating).get() == .null)
    }

    @Test func displayAndClipboardText() {
        #expect(CellValueCodec.display(.string("in_progress"), for: status) == "In progress")
        #expect(CellValueCodec.clipboardText(.number(3), for: GridField(key: "q", label: "Q", type: .number)) == "3")
        #expect(CellValueCodec.clipboardText(.bool(true), for: GridField(key: "b", label: "B", type: .boolean)) == "TRUE")
    }
}

struct PastePlannerTests {
    let fields = [
        GridField(key: "title", label: "Title", type: .text),
        GridField(key: "qty", label: "Qty", type: .number),
        GridField(key: "done", label: "Done", type: .boolean),
    ]

    func rows(_ count: Int) -> [GridRow] {
        (0..<count).map { GridRow(id: "r_\($0)", version: $0 + 1, position: "\($0)", data: ["title": .string("Row \($0)"), "qty": .number(1)]) }
    }

    @Test func fillsFromTheAnchorAndAddsExtraLinesAsNewRows() {
        let existing = rows(10)
        let plan = GridPastePlanner.plan(cells: TSV.parse("5\tTRUE\n6\tfalse\n7\tyes\n8\tno"), anchorRow: 8, anchorColumn: 1,
                                         fields: fields, rowCount: 10) { existing.indices.contains($0) ? existing[$0] : nil }
        #expect(plan.isValid)
        #expect(plan.updates.count == 2)
        #expect(plan.updates[0] == .init(rowIndex: 8, rowID: "r_8", version: 9, changes: ["qty": 5, "done": true], expect: ["qty": 1, "done": .null]))
        #expect(plan.updates[1].changes == ["qty": 6, "done": false])
        #expect(plan.newRowBatches == [[["qty": 7, "done": true], ["qty": 8, "done": false]]])
    }

    @Test func unchangedCellsProduceNoPatch() {
        let existing = rows(3)
        let plan = GridPastePlanner.plan(cells: [["Row 0", "1"]], anchorRow: 0, anchorColumn: 0, fields: fields, rowCount: 3) { existing[$0] }
        #expect(plan.updates.isEmpty)
        #expect(plan.isValid)
    }

    @Test func extraColumnsAreDroppedAndInvalidCellsRejectTheWholePaste() {
        let existing = rows(3)
        let plan = GridPastePlanner.plan(cells: [["x", "not a number", "TRUE", "extra", "more"]], anchorRow: 0, anchorColumn: 0,
                                         fields: fields, rowCount: 3) { existing[$0] }
        #expect(plan.droppedColumns == 2)
        #expect(!plan.isValid)
        #expect(plan.errors == [.init(line: 0, column: 1, fieldKey: "qty", message: "Enter a number.")])
    }

    @Test func oneValueFillsTheSelectedRows() {
        let existing = rows(10)
        let plan = GridPastePlanner.plan(cells: [["42"]], anchorRow: 2, anchorColumn: 1, selectedRows: [7, 2, 4],
                                         fields: fields, rowCount: 10) { existing[$0] }
        #expect(plan.updates.map(\.rowIndex) == [2, 4, 7])
        #expect(plan.updates.allSatisfy { $0.changes == ["qty": 42] })
    }

    @Test func rowsStillLoadingBlockThePaste() {
        let plan = GridPastePlanner.plan(cells: [["a"], ["b"]], anchorRow: 0, anchorColumn: 0, fields: fields, rowCount: 5) { _ in nil }
        #expect(plan.unloadedRows == [0, 1])
        #expect(!plan.isValid)
    }

    @Test func newRowsAreChunkedToTheBatchLimit() {
        let text = (0..<1_200).map { "Row \($0)" }.joined(separator: "\n")
        let plan = GridPastePlanner.plan(cells: TSV.parse(text), anchorRow: 0, anchorColumn: 0, fields: fields, rowCount: 0) { _ in nil }
        #expect(plan.newRowBatches.map(\.count) == [500, 500, 200])
        #expect(plan.newRowCount == 1_200)
    }

    @Test func copyProducesTSVInColumnOrder() {
        let existing = rows(3)
        let text = GridPastePlanner.copyText(rows: [2, 0], fields: fields) { existing[$0] }
        #expect(text == "Row 0\t1\t\nRow 2\t1\t")
    }
}
