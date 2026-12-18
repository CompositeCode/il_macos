import XCTest

/// Lists (SPECIFICATION.md 8, 18) end to end against the mock API: Ada owns the seeded "Reading log"
/// (title/author/status/rating/finished, 4 rows, a table view "All books" and a kanban view "By status").
@MainActor
final class ListsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func openLists() -> XCUIApplication {
        let app = signedInApp()
        app.element("sidebar-lists").click()
        XCTAssertTrue(app.element("lists-screen").waitForExistence(timeout: 10))
        return app
    }

    /// Opens a list from its card; the shell may open it in its own window or in place.
    private func openList(_ app: XCUIApplication, _ title: String = "Reading log") {
        let card = app.element("list-card-\(title)")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "\(title) should be listed")
        card.click()
        XCTAssertTrue(app.element("list-window").waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("data-grid").waitForExistence(timeout: 10))
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        expectation(for: predicate, evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    func testCreateListWithFields() {
        let app = openLists()
        app.element("lists-new").click()
        XCTAssertTrue(app.element("new-list-sheet").waitForExistence(timeout: 5))
        let title = app.textFields["new-list-title"]
        title.click()
        title.typeText("Chores")
        let first = app.textFields["new-field-label-0"]
        first.doubleClick()
        first.typeKey("a", modifierFlags: .command)
        first.typeText("Task")
        app.buttons["new-list-add-field"].click()
        let second = app.textFields["new-field-label-1"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.doubleClick()
        second.typeKey("a", modifierFlags: .command)
        second.typeText("Done")
        app.popUpButtons["new-field-type-1"].click()
        app.menuItems["Checkbox"].click()
        app.buttons["new-list-create"].click()
        XCTAssertTrue(app.element("list-window").waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("data-grid").waitForExistence(timeout: 10))
    }

    func testAddRowWithFormAndAddAnother() {
        let app = openLists()
        openList(app)
        app.buttons["list-add-row"].click()
        XCTAssertTrue(app.element("row-form").waitForExistence(timeout: 5))
        app.checkBoxes["row-add-another"].click()
        let title = app.element("row-field-title").textFields.firstMatch
        title.click()
        title.typeText("Notes on the Engine")
        app.buttons["row-form-submit"].click()
        // Add another keeps the form open and empties it.
        XCTAssertTrue(app.element("row-form").waitForExistence(timeout: 5))
        app.buttons["row-form-submit"].click()
        XCTAssertTrue(app.element("row-problem-title").waitForExistence(timeout: 5), "title is required")
        app.buttons["row-form-cancel"].click()
        waitForLabel(app.element("list-row-count"), containing: "5 rows")
    }

    func testEditCellInGridAndUndo() {
        let app = openLists()
        openList(app)
        let grid = app.tables["data-grid"]
        let firstCell = grid.cells.element(boundBy: 0)
        XCTAssertTrue(firstCell.waitForExistence(timeout: 10))
        firstCell.click()
        grid.typeText("Edited title\r")
        let edited = grid.cells.containing(NSPredicate(format: "value == 'Edited title'")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 10))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(grid.cells.containing(NSPredicate(format: "value == 'Sketch of the Analytical Engine'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testFieldsSheetChecksRowsBeforeTypeChange() {
        let app = openLists()
        openList(app)
        app.buttons["list-fields"].click()
        XCTAssertTrue(app.element("fields-sheet").waitForExistence(timeout: 5))
        app.element("field-row-author").click()
        app.popUpButtons["field-type"].click()
        app.menuItems["Number"].click()
        XCTAssertFalse(app.buttons["field-save"].isEnabled, "Check rows comes first")
        app.buttons["field-check-rows"].click()
        waitForLabel(app.element("field-check-result"), containing: "4 rows won't fit")
        XCTAssertTrue(app.buttons["field-save"].isEnabled)

        // Add a field with a visibility rule.
        app.buttons["fields-add"].click()
        let label = app.textFields["field-label"]
        label.click()
        label.typeText("Review")
        app.checkBoxes["field-visibility-toggle"].click()
        XCTAssertTrue(app.element("rule-field-0.0").waitForExistence(timeout: 5))
        app.buttons["field-save"].click()
        XCTAssertTrue(app.element("field-row-review").waitForExistence(timeout: 10))
        app.buttons["fields-done"].click()
    }

    func testFilterAndSortRows() {
        let app = openLists()
        openList(app)
        app.buttons["list-filter"].click()
        XCTAssertTrue(app.element("filter-popover").waitForExistence(timeout: 5))
        app.buttons["rule-add-condition-0"].click()
        app.popUpButtons["rule-field-0.0"].click()
        app.menuItems["Status"].click()
        app.popUpButtons["rule-value-0.0"].click()
        app.menuItems["Done"].click()
        app.buttons["filter-apply"].click()
        waitForLabel(app.element("list-filtered-count"), containing: "filtered 2")

        app.element("list-sort").click()
        app.menuItems["Rating"].hover()
        app.menuItems["sort-rating-desc"].click()
        waitForLabel(app.element("list-sort"), containing: "Rating")
    }

    func testKanbanAndViewManagement() {
        let app = openLists()
        openList(app)
        app.element("list-view-picker").click()
        app.menuItems["view-By status"].click()
        XCTAssertTrue(app.element("kanban-board").waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("kanban-column-done").exists)
        XCTAssertTrue(app.element("kanban-column-reading").exists)

        app.element("list-view-picker").click()
        app.menuItems["view-new"].hover()
        app.menuItems["view-new-calendar"].click()
        let name = app.textFields["view-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        app.buttons["view-name-sheet-submit"].click()
        XCTAssertTrue(app.element("calendar-view").waitForExistence(timeout: 10))
    }

    func testInspectorCommentsAndHistory() {
        let app = openLists()
        openList(app)
        app.tables["data-grid"].cells.element(boundBy: 0).click()
        app.buttons["list-inspector-toggle"].click()
        XCTAssertTrue(app.element("inspector-details").waitForExistence(timeout: 5))
        app.radioGroups["inspector-tab"].radioButtons["Comments"].click()
        let field = app.textFields["comment-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("A classic")
        app.buttons["comment-send"].click()
        XCTAssertTrue(app.staticTexts["A classic"].waitForExistence(timeout: 10))
        app.radioGroups["inspector-tab"].radioButtons["History"].click()
        XCTAssertTrue(app.element("inspector-history").waitForExistence(timeout: 5))
    }

    func testDeleteRowsWithUndo() {
        let app = openLists()
        openList(app)
        let grid = app.tables["data-grid"]
        grid.cells.element(boundBy: 0).click()
        grid.typeKey(.delete, modifierFlags: .command)
        waitForLabel(app.element("list-row-count"), containing: "3 rows")
        app.typeKey("z", modifierFlags: .command)
        waitForLabel(app.element("list-row-count"), containing: "4 rows")
    }

    func testDeleteAndRestoreList() {
        let app = openLists()
        openList(app)
        app.element("list-more").click()
        app.menuItems["list-delete"].click()
        app.buttons["list-delete-confirm"].click()
        // The list's window closes (or the overview comes back).
        app.windows.firstMatch.element("lists-scope-trash").click()
        let restore = app.element("lists-restore-Reading log")
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.click()
        app.element("lists-scope-mine").click()
        XCTAssertTrue(app.element("list-card-Reading log").waitForExistence(timeout: 10))
    }

    func testOverviewPresentationsAndFolders() {
        let app = openLists()
        XCTAssertTrue(app.element("list-card-Reading log").waitForExistence(timeout: 10))
        app.radioGroups["lists-presentation"].radioButtons["Data grid"].click()
        XCTAssertTrue(app.element("lists-grid").waitForExistence(timeout: 5))
        app.radioGroups["lists-presentation"].radioButtons["Tree"].click()
        XCTAssertTrue(app.element("lists-tree").waitForExistence(timeout: 5))
        app.radioGroups["lists-presentation"].radioButtons["Entity diagram"].click()
        XCTAssertTrue(app.element("diagram-node-Reading log").waitForExistence(timeout: 10))

        app.element("folder-new").click()
        let name = app.textFields["folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Projects")
        app.buttons["folder-name-sheet-submit"].click()
        XCTAssertTrue(app.element("folder-row-Projects").waitForExistence(timeout: 10))
    }

    func testNewListOffersTemplatesAndGitHubOrganisations() {
        let app = openLists()
        app.element("lists-new").click()
        XCTAssertTrue(app.element("new-list-sheet").waitForExistence(timeout: 5))
        app.radioGroups["new-list-tab"].radioButtons["From a template"].click()
        XCTAssertTrue(app.element("template-Task tracker").waitForExistence(timeout: 10))
        app.radioGroups["new-list-tab"].radioButtons["GitHub issues"].click()
        // Ada's mock account has GitHub connected, with two organisations.
        let org = app.popUpButtons["github-org"]
        XCTAssertTrue(org.waitForExistence(timeout: 10))
        org.click()
        app.menuItems["analytical-society"].click()
        let repo = app.popUpButtons["github-repo"]
        XCTAssertTrue(repo.waitForExistence(timeout: 10))
        repo.click()
        XCTAssertFalse(app.menuItems["analytical-society/website"].exists, "repositories without issues aren't offered")
        app.menuItems["analytical-society/minutes"].click()
        waitForLabel(app.textFields["new-list-title"], containing: "minutes")
        XCTAssertTrue(app.buttons["new-list-create"].isEnabled)
    }

    func testGroupedTableShowsCollapsibleHeaders() {
        let app = openLists()
        openList(app)
        app.element("list-group").click()
        app.menuItems["group-status"].click()
        let done = app.element("grid-group-Done")
        XCTAssertTrue(done.waitForExistence(timeout: 10), "a header per status value")
        XCTAssertTrue(app.element("grid-group-Reading").exists)
        waitForLabel(done, containing: "2 rows")
        done.click()
        waitForLabel(done, containing: "collapsed")
        // Arrow keys move between rows and never land on a header.
        let grid = app.tables["data-grid"]
        grid.cells.element(boundBy: 0).click()
        grid.typeKey(.downArrow, modifierFlags: [])
        grid.typeKey(.downArrow, modifierFlags: [])
        XCTAssertEqual(grid.tableRows.matching(NSPredicate(format: "selected == true")).count, 1)
    }

    func testCalendarWeekView() {
        let app = openLists()
        openList(app)
        app.element("list-view-picker").click()
        app.menuItems["view-new"].hover()
        app.menuItems["view-new-calendar"].click()
        XCTAssertTrue(app.textFields["view-name"].waitForExistence(timeout: 5))
        app.buttons["view-name-sheet-submit"].click()
        XCTAssertTrue(app.element("calendar-month-grid").waitForExistence(timeout: 10))
        app.radioGroups["calendar-range"].radioButtons["Week"].click()
        XCTAssertTrue(app.element("calendar-week-grid").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("calendar-allday-0").exists, "date fields go in the all-day lane")
        XCTAssertTrue(app.element("calendar-day-6").exists)
        app.element("calendar-next").click()
        app.element("calendar-previous").click()
        app.radioGroups["calendar-range"].radioButtons["Month"].click()
        XCTAssertTrue(app.element("calendar-month-grid").waitForExistence(timeout: 5))
    }

    func testPersonPickerInTheAddRowForm() {
        let app = openLists()
        openList(app)
        // Add a Person field.
        app.buttons["list-fields"].click()
        XCTAssertTrue(app.element("fields-sheet").waitForExistence(timeout: 5))
        app.buttons["fields-add"].click()
        let label = app.textFields["field-label"]
        label.click()
        label.typeText("Recommended by")
        app.popUpButtons["field-type"].click()
        app.menuItems["Person"].click()
        app.buttons["field-save"].click()
        XCTAssertTrue(app.element("field-row-recommended_by").waitForExistence(timeout: 10))
        app.buttons["fields-done"].click()

        app.buttons["list-add-row"].click()
        XCTAssertTrue(app.element("row-form").waitForExistence(timeout: 5))
        app.buttons["reference-choose-recommended_by"].click()
        XCTAssertTrue(app.element("person-picker").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("person-picker-grace").waitForExistence(timeout: 10), "people Ada follows are offered first")
        let search = app.textFields["person-picker-search"]
        search.click()
        search.typeText("grace")
        app.element("person-picker-grace").click()
        XCTAssertTrue(app.element("person-picker").waitForNonExistence(timeout: 5), "a single choice closes the picker")
        waitForLabel(app.element("row-field-recommended_by"), containing: "Grace Hopper")
        app.buttons["row-form-cancel"].click()
    }
}
