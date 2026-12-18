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

    func testFormattingToolbarRendersInPreview() {
        let app = openDocuments()
        openDocument(app, "Engine design")
        let editor = app.element("doc-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("\nimportant")
        editor.typeKey(.leftArrow, modifierFlags: [.shift, .option])
        app.element("format-bold").click()
        XCTAssertTrue((editor.value as? String ?? "").contains("**important**"))
        app.element("format-bulletList").click()
        XCTAssertTrue((editor.value as? String ?? "").contains("- **important**"))
        XCTAssertTrue(app.element("doc-preview").exists)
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
}
