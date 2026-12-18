import XCTest

/// Documents (SPECIFICATION.md 7) end to end against the mock API.
@MainActor
final class DocumentsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func openDocuments() -> XCUIApplication {
        let app = signedInApp()
        app.element("sidebar-documents").click()
        XCTAssertTrue(app.element("documents-screen").waitForExistence(timeout: 10))
        return app
    }

    private func openDocument(_ app: XCUIApplication, _ title: String) {
        let row = app.element("doc-row-\(title)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(title) should be listed")
        row.click()
        XCTAssertTrue(app.element("doc-editor").waitForExistence(timeout: 10))
    }

    func testCreateBlankDocumentAndAutosave() {
        let app = openDocuments()
        app.element("docs-new").click()
        let title = app.textFields["new-doc-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.click()
        title.typeText("Shopping list")
        app.buttons["new-doc-create"].click()

        let editor = app.element("doc-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.click()
        editor.typeText("Milk and eggs")
        let status = app.staticTexts["doc-save-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        let saved = NSPredicate(format: "value == 'Saved' OR label == 'Saved'")
        expectation(for: saved, evaluatedWith: status)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.element("doc-row-Shopping list").waitForExistence(timeout: 10))
    }

    /// The Markdown source pane of the Yjs editor (spec 7.3 Show Markdown source).
    private func markdownSource(_ app: XCUIApplication) -> String {
        if !app.element("doc-markdown-source").exists { app.element("doc-toggle-preview").click() }
        let source = app.element("doc-markdown-source")
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        return source.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n") + (source.value as? String ?? "")
    }

    private func waitForSource(_ app: XCUIApplication, contains text: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if markdownSource(app).contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("Markdown source should contain \(text)", file: file, line: line)
    }

    func testFormattingToolbarAppliesToTheLiveEditor() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\nimportant")
        editor.typeKey(.leftArrow, modifierFlags: [.shift, .option])
        app.element("format-bold").click()
        XCTAssertEqual(app.element("format-bold").value as? String, "On", "the toolbar shows the active mark")
        app.element("format-bulletList").click()
        waitForSource(app, contains: "- **important**")
    }

    func testMarkdownShortcutsAndSlashEmbed() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\n## Parts\n- the mill\n\n[ ] build it\n\n/doc welcome")
        XCTAssertTrue(app.element("slash-menu").waitForExistence(timeout: 5))
        editor.typeKey(.return, modifierFlags: [])
        waitForSource(app, contains: "## Parts")
        waitForSource(app, contains: "- the mill")
        waitForSource(app, contains: "- [ ] build it")
        waitForSource(app, contains: "\"il-embed\")")
    }

    func testLinkSheetAddsAndRemovesALink() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\nhelp")
        editor.typeKey(.leftArrow, modifierFlags: [.shift, .option])
        editor.typeKey("k", modifierFlags: .command)
        let url = app.textFields["link-url"]
        XCTAssertTrue(url.waitForExistence(timeout: 5))
        url.typeText("interlinedlist.com/help\r")
        waitForSource(app, contains: "[help](https://interlinedlist.com/help)")
        editor.click()
        editor.typeKey(.leftArrow, modifierFlags: [])
        editor.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(app.buttons["link-remove"].waitForExistence(timeout: 5))
        app.buttons["link-remove"].click()
        waitForSource(app, contains: "\nhelp")
    }

    func testSendSelectionBubble() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeKey(.leftArrow, modifierFlags: [.shift, .option])
        let bubble = app.buttons["doc-send-selection-bubble"]
        XCTAssertTrue(bubble.waitForExistence(timeout: 5))
        bubble.click()
        XCTAssertTrue(app.element("send-to-sheet").waitForExistence(timeout: 5))
    }

    func testCommentOnSelectionAndResolve() {
        let app = openDocuments()
        openDocument(app, "Welcome to Documents")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.upArrow, modifierFlags: .command)
        editor.typeKey(.rightArrow, modifierFlags: [.shift, .command])
        app.buttons["doc-add-comment"].click()
        XCTAssertTrue(app.element("comment-quote").waitForExistence(timeout: 5))
        let field = app.textFields["comment-field"]
        field.click()
        field.typeText("Needs a subtitle")
        app.buttons["comment-send"].click()
        XCTAssertTrue(app.staticTexts["Needs a subtitle"].waitForExistence(timeout: 10))
        app.buttons["comment-resolve"].firstMatch.click()
        app.checkBoxes["comments-show-resolved"].click()
        XCTAssertTrue(app.buttons["comment-reopen"].firstMatch.waitForExistence(timeout: 10))
    }

    func testSaveNamedVersion() {
        let app = openDocuments()
        openDocument(app, "Welcome to Documents")
        app.radioGroups["doc-inspector"].radioButtons["Versions"].click()
        let name = app.textFields["version-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Before edits")
        app.buttons["version-save"].click()
        XCTAssertTrue(app.staticTexts["Before edits"].waitForExistence(timeout: 10))
    }

    func testShareWithPersonAndCreateLink() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        app.buttons["doc-share"].click()
        let handle = app.textFields["share-handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        handle.click()
        handle.typeText("linus")
        app.buttons["share-add-person"].click()
        XCTAssertTrue(app.element("share-grant-linus").waitForExistence(timeout: 10))
        app.buttons["share-create-link"].click()
        XCTAssertTrue(app.element("share-new-link").waitForExistence(timeout: 10), "the token is shown once")
        app.buttons["share-revoke-link"].firstMatch.click()
        app.buttons["share-done"].click()
    }

    func testFolderAndTrashRestore() {
        let app = openDocuments()
        app.element("docs-new-folder").click()
        let name = app.textFields["folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Recipes")
        app.buttons["folder-name-save"].click()
        XCTAssertTrue(app.element("docs-folder-Recipes").waitForExistence(timeout: 10))

        app.element("docs-scope-trash").click()
        let row = app.element("doc-row-Old draft")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.rightClick()
        app.menuItems["Restore"].click()
        app.element("docs-scope-mine").click()
        XCTAssertTrue(app.element("doc-row-Old draft").waitForExistence(timeout: 10))
    }

    func testPublishAsBlogPost() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        app.buttons["doc-publish"].click()
        let slug = app.textFields["publish-slug"]
        XCTAssertTrue(slug.waitForExistence(timeout: 10))
        XCTAssertEqual(slug.value as? String, "engine-design")
        app.buttons["publish-confirm"].click()
        let button = app.buttons["doc-publish"]
        expectation(for: NSPredicate(format: "label == 'Blog Post'"), evaluatedWith: button)
        waitForExpectations(timeout: 10)
    }

    // MARK: Phase 3 editor: tables, code language, list start, drops

    /// A table from the toolbar; the hover buttons add a row and a column, and the cell menu inserts
    /// another column and toggles the header row.
    func testTableHoverButtonsAndCellMenu() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\n")
        app.element("format-table").click()
        waitForSource(app, contains: "| --- | --- | --- |")
        let table = app.element("doc-table")
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        let addColumn = app.buttons["doc-table-add-column"]
        let addRow = app.buttons["doc-table-add-row"]
        // The buttons show while the pointer is over the table.
        table.hover()
        XCTAssertTrue(addColumn.waitForExistence(timeout: 5))
        addColumn.click()
        waitForSource(app, contains: "| --- | --- | --- | --- |")
        addRow.click()
        // Right-click a cell (drawn as static text until it's edited): Insert Column Right.
        table.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).rightClick()
        app.menuItems["Insert Column Right"].click()
        waitForSource(app, contains: "| --- | --- | --- | --- | --- |")
    }

    /// The language pop-up over a code block changes the fence's language.
    func testCodeBlockLanguagePicker() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\n```swift let x = 1")
        waitForSource(app, contains: "```swift")
        let picker = app.popUpButtons["doc-code-language"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems["Python"].click()
        waitForSource(app, contains: "```python")
    }

    /// Right-click in a numbered list: Start Numbering At… renumbers it.
    func testOrderedListStartNumber() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\n1. first\nsecond")
        waitForSource(app, contains: "1. first")
        editor.rightClick()
        app.menuItems["Start Numbering At…"].click()
        let field = app.textFields["doc-list-start"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.doubleClick()
        field.typeText("4\r")
        waitForSource(app, contains: "4. first")
    }

    /// Dragging a message (by its avatar) from the timeline onto a document open in its own window
    /// starts Send to… with that document chosen.
    func testDragMessageOntoAnOpenDocument() {
        let app = openDocuments()
        let row = app.element("doc-row-Engine design")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.rightClick()
        app.menuItems["Open in New Window"].click()
        let editor = app.element("doc-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        app.windows.element(boundBy: 1).element("sidebar-home").click()
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-m_'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        let handle = message.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.1))
        handle.press(forDuration: 0.6, thenDragTo: editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        XCTAssertTrue(app.element("send-to-sheet").waitForExistence(timeout: 10))
        let destination = app.element("send-to-destination")
        expectation(for: NSPredicate(format: "label CONTAINS 'Engine design' OR value CONTAINS 'Engine design'"), evaluatedWith: destination)
        waitForExpectations(timeout: 10)
    }
}
