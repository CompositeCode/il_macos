import Foundation
import ILMock
import Testing
@testable import ILCore

/// Lists (SPECIFICATION.md 8) through the service and generated client against the mock API.
@MainActor
struct ListsFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    func readingLog(_ session: Session) async throws -> ListItem {
        let summary = try #require(try await session.lists.lists().first { $0.title == "Reading log" })
        return try await session.lists.list(summary.id)
    }

    @Test func listDetailRowsFilterAndSort() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        #expect(list.fields.map(\.key) == ["title", "author", "status", "rating", "finished"])
        #expect(list.fields.first { $0.key == "status" }?.options.map(\.label) == ["To read", "Reading", "Done"])
        let all = try await session.lists.rows(list.id)
        #expect(all.items.count == 4)
        let done = try await session.lists.rows(list.id, filter: ["all": [["field": "status", "op": "eq", "value": "done"]]])
        #expect(done.items.count == 2)
        let sorted = try await session.lists.rows(list.id, sort: "rating:desc")
        #expect(sorted.items.first?.text("title") == "Sketch of the Analytical Engine")
        let views = try await session.lists.views(list.id)
        #expect(views.map(\.kind).sorted() == ["kanban", "table"])
    }

    @Test func rowEditConflictAndMerge() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        let row = try #require(try await session.lists.rows(list.id).items.first)
        guard case .saved(let saved) = try await session.lists.updateRow(list.id, row, changes: ["rating": 4]) else {
            Issue.record("expected saved"); return
        }
        #expect(saved.version == row.version + 1)
        // A stale edit to a different field still merges (server value equals `expect`).
        guard case .saved = try await session.lists.updateRow(list.id, row, changes: ["author": "L. F. Menabrea"]) else {
            Issue.record("expected merge"); return
        }
        // A stale edit to the same field conflicts.
        let result = try await session.lists.updateRow(list.id, row, changes: ["rating": 1])
        guard case .conflict(let conflicts, let current) = result else { Issue.record("expected conflict"); return }
        #expect(conflicts.map(\.key) == ["rating"])
        #expect(conflicts.first?.theirs == .number(4))
        #expect(current != nil)
        let history = try await session.lists.history(list.id, rowID: row.id)
        #expect(history.count == 2)
    }

    @Test func createWithFieldsRowsAndPlanLimit() async throws {
        let session = try await signedIn("terms@example.com")
        let fields: [JSONValue] = [["key": "task", "label": "Task", "type": "text", "required": true, "display_order": 0]]
        let list = try await session.lists.create(title: "Chores", description: nil, visibility: "private", folderID: nil, parentListID: nil,
                                                  fields: fields, rows: [["data": ["task": "Sweep"]]])
        #expect(list.rowCount == 1)
        do {
            _ = try await session.lists.create(title: "Second", description: nil, visibility: "private", folderID: nil, parentListID: nil, fields: fields)
            Issue.record("Free plan allows 1 list")
        } catch let error as ILError {
            #expect(error.isPlanRequired)
        }
        do {
            _ = try await session.lists.addRow(list.id, data: [:])
            Issue.record("required field")
        } catch let error as ILError {
            #expect(error.fields["task"] == "Required")
        }
        let count = try await session.lists.addRows(list.id, rows: [["task": "Dust"], ["task": "Mop"]])
        #expect(count == 2)
        #expect(try await session.lists.rows(list.id).items.count == 3)
    }

    @Test func fieldsTypeCheckArchiveRestoreReorder() async throws {
        let session = try await signedIn()
        var list = try await readingLog(session)
        let check = try await session.lists.updateField(list.id, key: "author", ["type": "number"], schemaETag: list.schemaETag, dryRun: true)
        #expect(check.failing == 4, "authors aren't numbers")
        _ = try await session.lists.addField(list.id, ["key": "pages", "label": "Pages", "type": "number"], schemaETag: list.schemaETag)
        await #expect(throws: ILError.self, "stale schema version") {
            _ = try await session.lists.addField(list.id, ["key": "isbn", "label": "ISBN", "type": "text"], schemaETag: list.schemaETag)
        }
        list = try await session.lists.list(list.id)
        try await session.lists.archiveField(list.id, key: "pages", schemaETag: list.schemaETag)
        list = try await session.lists.list(list.id)
        #expect(!list.fields.map(\.key).contains("pages"))
        try await session.lists.restoreField(list.id, key: "pages", schemaETag: list.schemaETag)
        list = try await session.lists.list(list.id)
        try await session.lists.reorderFields(list.id, keys: ["status", "title", "author", "rating", "finished", "pages"], schemaETag: list.schemaETag)
        #expect(try await session.lists.list(list.id).fields.first?.key == "status")
    }

    @Test func moveDeleteRestoreCommentsViews() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        let rows = try await session.lists.rows(list.id).items
        let moved = try await session.lists.moveRow(list.id, rows[3], after: rows[0].id)
        let order = try await session.lists.rows(list.id).items.map(\.id)
        #expect(order[1] == moved.id)
        try await session.lists.deleteRow(list.id, rows[0])
        #expect(try await session.lists.rows(list.id).items.count == 3)
        _ = try await session.lists.restoreRow(list.id, rowID: rows[0].id)
        let comment = try await session.lists.addComment(list.id, rowID: rows[1].id, body: "Great read @grace")
        #expect(try await session.lists.comments(list.id, rowID: rows[1].id).map(\.id) == [comment.id])
        let view = try await session.lists.createView(list.id, name: "Calendar", kind: "calendar", shared: false, config: ["date_field": "finished"])
        #expect(view.dateField == "finished")
        let fork = try await session.lists.forkView(list.id, viewID: view.id)
        #expect(fork.scope == "personal")
        try await session.lists.setDefaultView(list.id, viewID: fork.id)
        try await session.lists.deleteView(list.id, viewID: view.id)
    }

    @Test func organizingImportExportAndTemplates() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        try await session.lists.createFolder(name: "Archive", parentID: nil)
        #expect(try await session.lists.folders().map(\.name).sorted() == ["Archive", "Reading"])
        let child = try await session.lists.create(title: "Favourite quotes", description: nil, visibility: "private", folderID: nil,
                                                   parentListID: list.id, fields: [["key": "quote", "label": "Quote", "type": "text"]])
        try await session.lists.connect(from: list.id, to: child.id, label: "quotes from")
        #expect(try await session.lists.connections(list.id).count == 1)
        let graph = try await session.lists.graph()
        #expect(graph["edges"]?.arrayValue?.count == 2, "one connection and one parent link")
        let export = try await session.lists.export(list.id, format: "csv")
        #expect(export.text?.hasPrefix("title,author,status") == true)
        let upload = try await session.media.upload(Data("Title,Author\nA,B".utf8), filename: "books.csv", contentType: "text/csv", purpose: "import")
        _ = try await session.lists.importRows(list.id, mediaID: upload, mapping: ["Title": "title", "Author": "author"])
        #expect(try await session.lists.rows(list.id).items.count == 6)
        let templates = try await session.lists.templates()
        #expect(templates.contains { $0.name == "Task tracker" })
        let copy = try await session.lists.duplicate(list.id, title: "Reading log copy", includeRows: true)
        #expect(copy.rowCount == 6)
        try await session.lists.delete(copy.id)
        #expect(try await session.lists.lists(scope: "trash").map(\.id) == [copy.id])
        _ = try await session.lists.restore(copy.id)
    }
}
