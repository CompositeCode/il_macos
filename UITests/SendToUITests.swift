import XCTest

/// Send to… (SPECIFICATION.md 12) end to end against the mock API.
@MainActor
final class SendToUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testMessageToNewListThenUndo() {
        let app = signedInApp()
        let more = app.menuButtons.matching(identifier: "message-more").firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.click()
        app.menuItems["message-send-to"].click()
        XCTAssertTrue(app.element("send-to-sheet").waitForExistence(timeout: 10))
        app.buttons["send-to-preview"].click()
        XCTAssertTrue(app.element("send-to-rows").waitForExistence(timeout: 10))
        app.buttons["send-to-send"].click()
        XCTAssertTrue(app.element("send-to-done").waitForExistence(timeout: 10))
        app.buttons["send-to-undo"].click()
        XCTAssertTrue(app.element("send-to-sheet").waitForNonExistence(timeout: 10))
    }

    func testTagToDocument() {
        let app = signedInApp()
        app.buttons["#history"].firstMatch.click()
        app.buttons["tag-send-to"].click()
        app.buttons["send-to-new-document"].click()
        app.buttons["send-to-preview"].click()
        XCTAssertTrue(app.textViews["send-to-markdown"].waitForExistence(timeout: 10))
        app.buttons["send-to-send"].click()
        XCTAssertTrue(app.element("send-to-done").waitForExistence(timeout: 10))
    }
}

@MainActor
final class SendRowsUITests: XCTestCase {
    func testSelectedRowsToDocument() {
        let app = signedInApp()
        app.element("sidebar-lists").click()
        let reading = app.staticTexts["Reading log"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 10))
        reading.doubleClick()
        app.tables.firstMatch.cells.firstMatch.click()
        app.typeKey("s", modifierFlags: [.command, .option])
        XCTAssertTrue(app.element("send-to-sheet").waitForExistence(timeout: 10))
        app.buttons["send-to-new-document"].click()
        app.buttons["send-to-preview"].click()
        app.buttons["send-to-send"].click()
        XCTAssertTrue(app.element("send-to-done").waitForExistence(timeout: 10))
    }
}
