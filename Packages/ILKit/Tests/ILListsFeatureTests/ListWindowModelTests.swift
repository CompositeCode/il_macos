import Foundation
import ILMock
import Testing
@testable import ILCore
@testable import ILGrid
@testable import ILListsFeature

/// The list window's state: views and their settings, board rows, live schema/view events, form conflicts.
@MainActor
struct ListWindowModelTests {
    let mock = MockInterlinedList()

    @Test func loadsTheDefaultViewAndSwitchesToKanban() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        #expect(model.list?.title == "Reading log")
        #expect(model.views.count == 2)
        #expect(model.currentView?.name == "All books")
        #expect(model.kind == "table")
        let grid = try #require(model.grid)
        await grid.cache.waitUntilIdle()
        #expect(grid.cache.rowCount == 4)

        let board = try #require(model.views.first { $0.kind == "kanban" })
        model.selectView(board.id)
        #expect(model.currentView?.kanbanField == "status")
        #expect(await eventually { model.boardRows.count == 4 })
    }

    @Test func groupingATableSortsByTheGroupFieldAndShowsHeaders() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        await model.applySort(GridSort(key: "rating", direction: .descending))
        await model.applyGroup("status")
        #expect(model.effectiveSort == GridSort(key: "status"), "one server sort key: the group field")
        let grouping = try #require(model.grouping)
        #expect(grouping.field.key == "status")
        let grid = try #require(model.grid)
        #expect(grid.groupKey == "status")
        #expect(await eventually { grid.cache.query.sort == GridSort(key: "status") })

        let controller = GridTableController(dataSource: grid.cache, fields: grid.gridFields)
        controller.setGrouping(grouping)
        grid.controller = controller
        await grid.cache.waitUntilIdle()
        #expect(await eventually { controller.layout?.headers.count == 3 })
        let headers = controller.layout?.headers ?? []
        #expect(headers.map { controller.groupLabel(for: $0.key) } == ["Done", "Reading", "To read"])
        #expect(headers.map(\.countText) == ["2", "1", "1"])
        #expect(controller.tableView.numberOfRows == 7)

        // A header click on another column can't re-sort a grouped table; on the group column it flips direction.
        grid.actions.sortChanged(GridSort(key: "title"))
        #expect(grid.message != nil)
        #expect(grid.cache.query.sort == GridSort(key: "status"))
        grid.actions.sortChanged(GridSort(key: "status", direction: .descending))
        #expect(grid.cache.query.sort == GridSort(key: "status", direction: .descending))
        #expect(await eventually { controller.layout.map { $0.headers.map { controller.groupLabel(for: $0.key) } } == ["To read", "Reading", "Done"] })
    }

    @Test func filterSortAndHiddenFieldsAreSavedToAnEditableView() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        #expect(model.canEditView, "the owner manages shared views")
        let done = RuleGroup(mode: .all, items: [.condition(RuleCondition(field: "status", op: .eq, value: "done"))])
        await model.applyFilter(done)
        await model.applySort(GridSort(key: "rating", direction: .descending))
        await model.applyHidden(["author"])
        let saved = try #require(try await session.lists.views(list.id).first { $0.id == model.currentViewID })
        #expect(saved.filter == done.json)
        #expect(saved.sort == "rating:desc")
        #expect(saved.hiddenFields == ["author"])
        let grid = try #require(model.grid)
        #expect(await eventually { grid.cache.rowCount == 2 })
        #expect(!grid.gridFields.contains { $0.key == "author" })

        // Reopening takes the view's settings.
        let reopened = ListWindowModel(listID: list.id)
        await reopened.load(session)
        #expect(reopened.filter.json == done.json)
        #expect(reopened.sort == GridSort(key: "rating", direction: .descending))
        #expect(reopened.hidden == ["author"])
    }

    @Test func viewManagement() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        await model.createView(name: "Finished", kind: "calendar", shared: false)
        #expect(model.currentView?.name == "Finished")
        #expect(model.currentView?.dateField == "finished", "a calendar picks the date field")
        #expect(model.currentView?.scope == "personal")
        let personal = try #require(model.currentView)
        await model.renameView(personal, to: "By date")
        #expect(model.currentView?.name == "By date")
        await model.shareWithEveryone(personal)
        #expect(model.currentView?.isShared == true)
        await model.forkView(try #require(model.currentView))
        #expect(model.currentView?.scope == "personal")
        await model.makeMyDefault(try #require(model.currentView))
        #expect(model.notice != nil)
        let fork = try #require(model.currentView)
        await model.deleteView(fork)
        #expect(!model.views.contains { $0.id == fork.id })
        #expect(model.currentView != nil)
    }

    @Test func schemaAndViewEventsReload() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        model.connect(session)
        defer { model.disconnect() }
        let other = try await signedIn(mock)
        _ = try await other.lists.addField(list.id, ["key": "pages", "label": "Pages", "type": "number"], schemaETag: list.schemaETag)
        #expect(await eventually { model.fields.contains { $0.key == "pages" } }, "schema.changed refetches the fields")
        #expect(await eventually { model.grid?.gridFields.contains { $0.key == "pages" } == true })
        _ = try await other.lists.createView(list.id, name: "Shared later", kind: "gallery", shared: true)
        let view = try #require(try await other.lists.views(list.id).first { $0.name == "Shared later" })
        try await other.lists.deleteView(list.id, viewID: view.id)
        #expect(await eventually { !model.views.contains { $0.name == "Shared later" } })
    }

    @Test func boardEditsConflictAndResolve() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        model.selectView(try #require(model.views.first { $0.kind == "kanban" }).id)
        #expect(await eventually { model.boardRows.count == 4 })
        let row = try #require(model.boardRows.first { $0.text("status") == "todo" })
        // Dragging the card to "Reading" saves the group field.
        #expect(await model.update(row, changes: ["status": "reading"]) == nil)
        #expect(model.boardRows.first { $0.id == row.id }?.text("status") == "reading")
        // A stale card conflicts; Take theirs keeps the server value, Keep mine overwrites.
        let conflict = try #require(await model.update(row, changes: ["status": "done"]))
        #expect(conflict.conflicts.first?.theirs == "reading")
        #expect(await model.resolve(conflict, choices: ["status": .keepMine]) == nil)
        #expect(try await session.lists.row(list.id, rowID: row.id).text("status") == "done")
        // Invalid values are refused locally.
        #expect(await model.update(try #require(model.boardRows.first), changes: ["status": "lost"]) == nil)
        #expect(model.error?.fields["status"] != nil)
    }
}

/// Field drafts (8.4), CSV import parsing (8.10), tree and graph layout, conflict choices.
@MainActor
struct ListsFeatureHelperTests {
    @Test func fieldDraftKeysFollowTheLabelUntilSavedOrEdited() {
        var draft = FieldDraft(label: "Due date", type: "date")
        #expect(draft.key == "due_date")
        draft.label = "When it's due"
        #expect(draft.key == "when_it_s_due")
        draft.key = "due"
        draft.keyEdited = true
        draft.label = "Deadline"
        #expect(draft.key == "due", "an edited key stays")
        var saved = FieldDraft(FieldItem(["key": "status", "label": "Status", "type": "select", "options": [["value": "a", "label": "A"]]]))
        saved.label = "State"
        #expect(saved.key == "status", "keys can't change after saving")
        #expect(FieldDraft(label: "Level", type: "priority").options.map(\.value) == ["low", "medium", "high", "urgent"])
    }

    @Test func fieldDraftJSONAndChanges() {
        let rule = RuleGroup(mode: .all, items: [.condition(RuleCondition(field: "status", op: .eq, value: "done"))])
        var draft = FieldDraft(label: "Review", type: "textarea")
        draft.required = true
        draft.helpText = "What did you think?"
        draft.visibility = rule
        draft.validation = ["max_length": 500, "min": 3]
        draft.defaultMode = .fixed
        draft.defaultValue = "Loved it"
        let json = draft.json(displayOrder: 5)
        #expect(json["key"] == "review")
        #expect(json["display_order"] == 5)
        #expect(json["visibility"] == rule.json)
        #expect(json["validation"] == ["max_length": 500], "keys that don't apply to the type are dropped")
        #expect(json["default_value"] == "Loved it")

        let original = FieldItem(json)
        var edited = FieldDraft(original)
        #expect(edited.changes(from: original).isEmpty)
        edited.visibility = nil
        edited.label = "My review"
        edited.defaultMode = .none
        let changes = edited.changes(from: original)
        #expect(changes["label"] == "My review")
        #expect(changes["visibility"] == .null, "a removed rule is cleared with null")
        #expect(changes.keys.contains("default_value"))
        #expect(changes["key"].isMissing)
    }

    @Test func fieldDraftProblems() {
        var draft = FieldDraft(label: "", type: "select")
        var problems = draft.problems(otherKeys: [], otherFieldKeys: [])
        #expect(problems.contains("Enter a label."))
        #expect(problems.contains("Add at least one option."))
        draft.label = "Status"
        draft.options = [.init(value: "a", label: "A"), .init(value: "a", label: "B")]
        problems = draft.problems(otherKeys: ["status"], otherFieldKeys: [])
        #expect(problems.contains { $0.contains("already uses the key") })
        #expect(problems.contains("Option values must be unique."))
        var number = FieldDraft(label: "Score", type: "number")
        number.validation = ["min": 10, "max": 1]
        #expect(number.problems(otherKeys: [], otherFieldKeys: []).contains("Minimum is greater than maximum."))
        var text = FieldDraft(label: "Code", type: "text")
        text.validation = ["pattern": "(unclosed"]
        #expect(text.problems(otherKeys: [], otherFieldKeys: []).contains("The pattern isn't a valid regular expression."))
        #expect(!FieldDraft(label: "Link", type: "list_ref").problems(otherKeys: [], otherFieldKeys: []).isEmpty)
        var visible = FieldDraft(label: "Note", type: "text")
        visible.visibility = RuleGroup(mode: .all, items: [.condition(RuleCondition(field: "gone", op: .eq, value: "x"))])
        #expect(!visible.problems(otherKeys: [], otherFieldKeys: ["status"]).isEmpty, "rules can only reference existing fields")
        #expect(FieldDraft(label: "Day", type: "date").allowedDefaultModes.contains(.today))
    }

    @Test func csvParsesQuotesNewlinesAndSeparators() {
        let table = DelimitedTable.parse("\u{FEFF}Title,Notes,Pages\r\n\"Sketch, the\",\"Said \"\"hi\"\"\nthen left\",12\r\nShort\n")
        #expect(table.header == ["Title", "Notes", "Pages"])
        #expect(table.rows.count == 2)
        #expect(table.rows[0] == ["Sketch, the", "Said \"hi\"\nthen left", "12"])
        #expect(table.rows[1] == ["Short", "", ""], "short rows are padded")
        let tsv = DelimitedTable.parse("a\tb\n1\t2\n")
        #expect(tsv.header == ["a", "b"])
        #expect(tsv.rows == [["1", "2"]])
        #expect(DelimitedTable.guessType(["1", "2,500", ""]) == "number")
        #expect(DelimitedTable.guessType(["yes", "No"]) == "boolean")
        #expect(DelimitedTable.guessType(["2026-01-02"]) == "date")
        #expect(DelimitedTable.guessType(["a@b.co"]) == "email")
        #expect(DelimitedTable.guessType(["https://x.y"]) == "url")
        #expect(DelimitedTable.guessType(["mixed", "1"]) == "text")
        #expect(DelimitedTable.value("2,500", type: "number") == .number(2500))
        #expect(DelimitedTable.value("Yes", type: "boolean") == .bool(true))
        #expect(DelimitedTable.value("  ", type: "text").isMissing)
    }

    @Test func treeNestsByParentLinkAndSurvivesCycles() {
        func row(_ id: String, parent: String?) -> RowItem {
            RowItem(id: id, data: parent.map { ["parent": .string($0)] } ?? [:], version: 1, position: id)
        }
        let rows = [row("r_a", parent: nil), row("r_b", parent: "r_a"), row("r_c", parent: "r_b"), row("r_d", parent: "r_missing"),
                    row("r_x", parent: "r_y"), row("r_y", parent: "r_x")]
        let tree = RowTreeView.build(rows, parentKey: "parent")
        #expect(tree.map(\.id).sorted() == ["r_a", "r_d", "r_x", "r_y"], "unknown parents are roots; a cycle is cut")
        #expect(tree.first { $0.id == "r_a" }?.children?.first?.children?.first?.id == "r_c")
    }

    @Test func graphLayoutPlacesChildrenRightOfParents() {
        let graph: JSONValue = [
            "nodes": [
                ["id": "l_1", "title": "Parent", "parent_list_id": nil, "folder_id": nil, "row_count": 3, "visibility": "private", "source": "local", "my_role": "owner", "fields": []],
                ["id": "l_2", "title": "Child", "parent_list_id": "l_1", "folder_id": nil, "row_count": 1, "visibility": "private", "source": "local", "my_role": "owner", "fields": []],
            ],
            "edges": [["id": "parent:l_2", "from": "l_1", "to": "l_2", "label": nil, "kind": "parent"]],
        ]
        let layout = ListGraphLayout(graph)
        let parent = layout.nodes.first { $0.id == "l_1" }!.position
        let child = layout.nodes.first { $0.id == "l_2" }!.position
        #expect(child.x > parent.x)
        #expect(layout.edges.first?.kind == "parent")
        #expect(layout.size.width > child.x)
    }

    @Test func conflictChoicesMapToTheGridResolution() {
        let choices = ConflictSheet.choices(from: ["a": .mine, "b": .theirs, "c": .merge], merged: ["c": "both"])
        #expect(choices == ["a": .keepMine, "b": .takeTheirs, "c": .merged("both")])
    }
}
