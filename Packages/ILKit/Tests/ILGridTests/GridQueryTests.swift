import Foundation
import ILCore
import Testing
@testable import ILGrid

struct GridQueryTests {
    let fields = [GridField(key: "title", label: "Title", type: .text), GridField(key: "due", label: "Due", type: .date)]

    @Test func sortParameter() {
        #expect(GridSort(key: "due").parameter == "due:asc")
        #expect(GridSort(key: "updated_at", direction: .descending).parameter == "updated_at:desc")
        #expect(GridSort(parameter: "due:desc") == GridSort(key: "due", direction: .descending))
        #expect(GridSort(parameter: "due") == GridSort(key: "due", direction: .ascending))
        #expect(GridSort(parameter: "due:sideways") == nil)
        #expect(GridSort(parameter: ":asc") == nil)
        #expect(GridSort(parameter: "a:b:c") == nil)
    }

    @Test func headerClicksCycleOneKey() {
        let asc = GridSort.next(after: nil, clicking: "title")
        #expect(asc == GridSort(key: "title", direction: .ascending))
        let desc = GridSort.next(after: asc, clicking: "title")
        #expect(desc == GridSort(key: "title", direction: .descending))
        #expect(GridSort.next(after: desc, clicking: "title") == nil)
        // Another column replaces the key (the API sorts by one key).
        #expect(GridSort.next(after: desc, clicking: "due") == GridSort(key: "due", direction: .ascending))
    }

    @Test func queryItemsForAPage() {
        let query = GridQuery(filter: ["all": [["op": "eq", "field": "status", "value": "done"]]],
                              sort: GridSort(key: "due", direction: .descending), search: "milk")
        let items = query.queryItems(limit: 500, offset: 200)
        let dict = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(dict["limit"] == "100") // clamped to the API's maximum
        #expect(dict["offset"] == "200")
        #expect(dict["include"] == "total")
        #expect(dict["sort"] == "due:desc")
        #expect(dict["q"] == "milk")
        // Canonical JSON: sorted keys, so equal filters build equal URLs.
        #expect(dict["filter"] == #"{"all":[{"field":"status","op":"eq","value":"done"}]}"#)
    }

    @Test func cursorWinsOverOffsetAndZeroOffsetIsOmitted() {
        let names = GridQuery().queryItems(limit: 50, offset: 0).map(\.name)
        #expect(names == ["limit", "include"])
        let withCursor = GridQuery().queryItems(limit: 50, offset: 300, cursor: "abc", includeTotal: false)
        #expect(withCursor.map(\.name) == ["limit", "cursor"])
        #expect(GridQuery(viewID: "v_1").queryItems(limit: 0).first?.value == "1")
    }

    @Test func validatesFilterShapeAndSortKey() throws {
        try GridQuery(filter: ["any": []], sort: GridSort(key: "position")).validate(fields: fields)
        try GridQuery(sort: GridSort(key: "due")).validate(fields: fields)
        #expect(throws: GridQueryError.unknownSortKey("nope")) { try GridQuery(sort: GridSort(key: "nope")).validate(fields: fields) }
        #expect(throws: GridQueryError.filterNotAGroup) {
            try GridQuery(filter: ["field": "title", "op": "empty"]).validate(fields: fields)
        }
        #expect(throws: GridQueryError.filterNotAGroup) { try GridQuery(filter: ["all": [], "any": []]).validate(fields: fields) }
        var deep: JSONValue = ["all": []]
        for _ in 0..<8 { deep = ["all": [deep]] }
        #expect(throws: GridQueryError.filterTooDeep) { try GridQuery(filter: deep).validate(fields: fields) }
    }

    @Test func simulatedServerHonoursFilterAndSort() async throws {
        let server = SimulatedListServer(rowCount: 500, latency: 0...0)
        let done = try await server.fetchRows(query: GridQuery(filter: ["all": [["field": "status", "op": "eq", "value": "done"]]]), offset: 0, limit: 100)
        #expect(done.rows.allSatisfy { $0.data["status"] == "done" })
        let sorted = try await server.fetchRows(query: GridQuery(sort: GridSort(key: "qty", direction: .descending)), offset: 0, limit: 100)
        let quantities = sorted.rows.compactMap { $0.data["qty"].flatMap(CellValueCodec.numberValue) }
        #expect(quantities == quantities.sorted(by: >))
        // Empty values sort last ascending.
        let ascending = try await server.fetchRows(query: GridQuery(sort: GridSort(key: "qty")), offset: 400, limit: 100)
        #expect(ascending.rows.last?.data["qty"] == nil)
        #expect(ascending.hasMore == false)
    }
}
