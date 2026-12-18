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

    // MARK: Phase 4 screens: grid paging, row operations by ID, rules, sharing, organizing

    @Test func rowsPageOffsetSearchTotalAndOffsetLimit() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        let second = try await session.lists.rowsPage(list.id, offset: 2, limit: 2)
        #expect(second.rows.count == 2)
        #expect(second.total == 4)
        #expect(!second.hasMore)
        let first = try await session.lists.rowsPage(list.id, offset: 0, limit: 2)
        #expect(first.hasMore)
        #expect(first.nextCursor != nil)
        let continued = try await session.lists.rowsPage(list.id, cursor: first.nextCursor, limit: 2)
        #expect(continued.rows.map(\.id) == second.rows.map(\.id), "a cursor continues where the offset page ended")
        let search = try await session.lists.rowsPage(list.id, search: "somerville")
        #expect(search.rows.count == 2)
        #expect(search.total == 2)
        let filtered = try await session.lists.rowsPage(list.id, filter: ["all": [["field": "rating", "op": "gte", "value": 4]]], sort: "rating:desc")
        #expect(filtered.rows.map { $0.text("rating") } == ["5", "4"])
        await #expect(throws: ILError.self, "offset is limited to 10,000 (A-27/A-28)") {
            _ = try await session.lists.rowsPage(list.id, offset: 10_100)
        }
        let all = try await session.lists.allRows(list.id, sort: "title:asc")
        #expect(all.rows.count == 4)
        #expect(!all.truncated)
    }

    @Test func rowByIDBatchAddMoveDeleteManyAndRestore() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        let rows = try await session.lists.rowsPage(list.id).rows
        let fetched = try await session.lists.row(list.id, rowID: rows[0].id)
        #expect(fetched.id == rows[0].id)
        let added = try await session.lists.batchAddRows(list.id, rows: [["title": "Notes"], ["title": "Letters"]])
        #expect(added.map { $0.text("title") } == ["Notes", "Letters"])
        let moved = try await session.lists.moveRow(list.id, rowID: added[1].id, version: added[1].version, before: rows[0].id)
        #expect(moved.version == added[1].version + 1)
        #expect(try await session.lists.rowsPage(list.id).rows.first?.id == added[1].id)
        let deleted = try await session.lists.deleteRows(list.id, ids: added.map(\.id))
        #expect(deleted == added.map(\.id))
        await #expect(throws: ILError.self) { _ = try await session.lists.row(list.id, rowID: added[0].id) }
        _ = try await session.lists.restoreRow(list.id, rowID: added[0].id)
        #expect(try await session.lists.rowsPage(list.id).total == 5)
        // A stale patch to a changed key conflicts and carries the server's row.
        guard case .saved = try await session.lists.patchRow(list.id, rowID: rows[1].id, version: rows[1].version,
                                                              changes: ["status": "done"], expect: ["status": "reading"]) else {
            Issue.record("expected saved"); return
        }
        guard case .conflict(let conflicts, let current) = try await session.lists.patchRow(
            list.id, rowID: rows[1].id, version: rows[1].version, changes: ["status": "todo"], expect: ["status": "reading"]) else {
            Issue.record("expected conflict"); return
        }
        #expect(conflicts.first?.theirs == "done")
        #expect(current?.version == rows[1].version + 1)
    }

    @Test func visibilityRulesAndViewFiltersSurviveTheGeneratedBodies() async throws {
        let session = try await signedIn()
        var list = try await readingLog(session)
        let rule: JSONValue = ["all": [["field": "status", "op": "eq", "value": "done"]]]
        _ = try await session.lists.addField(list.id, ["key": "review", "label": "Review", "type": "textarea", "visibility": rule],
                                             schemaETag: list.schemaETag)
        list = try await session.lists.list(list.id)
        #expect(list.fields.first { $0.key == "review" }?.visibility == rule, "visibility is sent with a body patch (A-26)")
        _ = try await session.lists.updateField(list.id, key: "review", ["visibility": .null], schemaETag: list.schemaETag)
        list = try await session.lists.list(list.id)
        #expect(list.fields.first { $0.key == "review" }.map { $0.visibility.isMissing } == true, "null clears the rule")

        let view = try await session.lists.createView(list.id, name: "Done", kind: "table", shared: true,
                                                      config: ["filter": rule, "sort": [["field": "rating", "direction": "desc"]], "hidden_columns": ["author"]])
        #expect(view.filter == rule)
        #expect(view.sort == "rating:desc")
        #expect(view.hiddenFields == ["author"])
        #expect(try await session.lists.rowsPage(list.id, viewID: view.id).rows.count == 2, "view_id applies the view's filter")
        let changed = try await session.lists.updateView(list.id, viewID: view.id, ["config": view.config(setting: "filter", to: .null)])
        #expect(changed.filter.isMissing)
        #expect(changed.sort == "rating:desc", "other config keys are kept")
        let shared = try await session.lists.setDefaultViewForEveryone(list.id, viewID: view.id)
        #expect(shared.isDefault)
        #expect(try await session.lists.views(list.id).filter(\.isDefault).map(\.id) == [view.id])
    }

    @Test func listSharingWatchingAndSharedScope() async throws {
        let ada = try await signedIn()
        let list = try await readingLog(ada)
        let access = try await ada.sharing.access(.lists, list.id)
        #expect(access.visibility == "private")
        _ = try await ada.sharing.grant(.lists, list.id, handle: "linus", role: .editor)
        try await ada.sharing.watch(.lists, list.id)
        #expect(try await ada.lists.lists(scope: "watching").map(\.id) == [list.id])
        #expect(try await ada.lists.list(list.id).watching == true)

        let linus = try await signedIn("linus@example.com")
        let shared = try await linus.lists.lists(scope: "shared")
        #expect(shared.map(\.id) == [list.id])
        #expect(shared.first?.myRole == "editor")
        let seen = try await linus.lists.list(list.id)
        #expect(seen.canEditRows && !seen.canManage)
    }

    @Test func foldersMoveListsBreadcrumbsContributorsAndTemplates() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        try await session.lists.createFolder(name: "Projects", parentID: nil)
        let projects = try #require(try await session.lists.folders().first { $0.name == "Projects" })
        try await session.lists.createFolder(name: "2026", parentID: projects.id)
        await #expect(throws: ILError.self, "names are unique within the parent") {
            try await session.lists.createFolder(name: "2026", parentID: projects.id)
        }
        let year = try #require(try await session.lists.folders().first { $0.name == "2026" })
        try await session.lists.moveFolder(year.id, toParent: nil)
        #expect(try await session.lists.folders().first { $0.id == year.id }?.parentID == nil, "explicit null moves to the top level")
        try await session.lists.move(list.id, toFolder: year.id)
        #expect(try await session.lists.folders().first { $0.id == year.id }?.listCount == 1)
        try await session.lists.move(list.id, toFolder: nil)
        #expect(try await session.lists.list(list.id).folderID == nil)

        let child = try await session.lists.create(title: "Quotes", description: nil, visibility: "private", folderID: nil, parentListID: list.id,
                                                   fields: [["key": "quote", "label": "Quote", "type": "text"]])
        #expect(try await session.lists.list(child.id).breadcrumbs.map(\.title) == ["Reading log"])
        try await session.lists.setParent(child.id, parentListID: nil)
        #expect(try await session.lists.list(child.id).breadcrumbs.isEmpty)

        let row = try #require(try await session.lists.rowsPage(list.id).rows.first)
        _ = try await session.lists.updateRow(list.id, row, changes: ["rating": 2])
        _ = try await session.lists.addRow(list.id, data: ["title": "New"])
        let contributors = try await session.lists.contributors(list.id)
        #expect(contributors.first?.handle == "ada")
        #expect(contributors.first?.edits == 2)

        let template = try #require(try await session.lists.templates().first { $0.name == "Task tracker" })
        #expect(template.fields.map(\.key) == ["task", "done"])
        #expect(template.sampleRows.first?["task"] == "Write the spec")
    }

    @Test func rowEventsReachTheListChannel() async throws {
        let session = try await signedIn()
        let list = try await readingLog(session)
        var events: [String] = []
        let listener = session.hub.listen("row.") { event in
            if event.channel == "list/\(list.id)" { events.append(event.type) }
        }
        defer { session.hub.stopListening(listener) }
        let row = try await session.lists.addRow(list.id, data: ["title": "Event"])
        _ = try await session.lists.updateRow(list.id, row, changes: ["author": "Someone"])
        try await session.lists.deleteRows(list.id, ids: [row.id])
        _ = try await session.lists.restoreRow(list.id, rowID: row.id)
        #expect(await eventually { events == ["row.created", "row.updated", "row.deleted", "row.created"] })
    }
}
