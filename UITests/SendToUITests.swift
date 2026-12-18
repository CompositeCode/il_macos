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

    /// Dragging a message by its avatar onto a recent list in the sidebar opens Send to… with that list chosen.
    func testDragMessageOntoARecentList() {
        let app = signedInApp()
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-m_'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        let target = app.element("sidebar-recent-list-Reading log")
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        let handle = message.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.1))
        handle.press(forDuration: 0.6, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(app.element("send-to-sheet").waitForExistence(timeout: 10))
        waitForLabel(app.element("send-to-destination"), containing: "Reading log")
        app.buttons["send-to-preview"].click()
        app.buttons["send-to-send"].click()
        XCTAssertTrue(app.element("send-to-done").waitForExistence(timeout: 10))
    }

    /// Dragging a list card onto a recent document in the sidebar.
    func testDragListOntoARecentDocument() {
        let app = signedInApp()
        app.element("sidebar-lists").click()
        let card = app.element("list-card-Reading log")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let target = app.element("sidebar-recent-document-Engine design")
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        card.press(forDuration: 0.6, thenDragTo: target)
        XCTAssertTrue(app.element("send-to-sheet").waitForExistence(timeout: 10))
        waitForLabel(app.element("send-to-destination"), containing: "Engine design")
        app.buttons["send-to-preview"].click()
        XCTAssertTrue(app.textViews["send-to-markdown"].waitForExistence(timeout: 10))
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        expectation(for: predicate, evaluatedWith: element)
        waitForExpectations(timeout: timeout)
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
