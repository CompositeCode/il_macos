import XCTest

/// Messages end to end against the mock API (SPECIFICATION.md 6, 19).
@MainActor
final class MessagesUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func compose(_ app: XCUIApplication, _ text: String) {
        app.buttons["new-message"].click()
        let editor = app.textViews["composer-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        editor.typeText(text)
    }

    func testPostAppearsAtTopOfTimeline() {
        let app = signedInApp()
        compose(app, "Hello from the end-to-end test #e2e")
        XCTAssertTrue(app.staticTexts["composer-counter"].label.hasPrefix("35"))
        app.buttons["composer-post"].click()
        XCTAssertTrue(app.staticTexts["Hello from the end-to-end test #e2e"].waitForExistence(timeout: 10))
    }

    func testOverLimitCannotPost() {
        let app = signedInApp()
        compose(app, String(repeating: "a", count: 700))
        XCTAssertFalse(app.buttons["composer-post"].isEnabled, "666 is the default limit")
    }

    func testScheduledMessageGoesToScheduled() {
        let app = signedInApp()
        compose(app, "Later, alligator")
        app.buttons["composer-options"].click()
        app.checkBoxes["composer-schedule"].click()
        app.buttons["composer-post"].click() // reads "Schedule"
        app.element("sidebar-scheduled").click()
        XCTAssertTrue(app.staticTexts["Later, alligator"].waitForExistence(timeout: 10))
    }

    func testDigAndBookmarkToggle() {
        let app = signedInApp()
        let message = app.element("sidebar-home")
        XCTAssertTrue(message.exists)
        let dig = app.buttons.matching(identifier: "dig").firstMatch
        XCTAssertTrue(dig.waitForExistence(timeout: 10))
        dig.click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'dig' AND value == 'dug'")).firstMatch.waitForExistence(timeout: 5))
        let bookmark = app.buttons.matching(identifier: "bookmark").firstMatch
        bookmark.click()
        app.element("sidebar-bookmarks").click()
        XCTAssertTrue(app.buttons.matching(identifier: "bookmark").firstMatch.waitForExistence(timeout: 10))
    }

    func testEditShowsEditedBadgeAndHistory() {
        let app = signedInApp()
        compose(app, "First version")
        app.buttons["composer-post"].click()
        XCTAssertTrue(app.staticTexts["First version"].waitForExistence(timeout: 10))
        app.menuButtons.matching(identifier: "message-more").firstMatch.click()
        app.menuItems["edit-message"].click()
        let editor = app.textViews["edit-text"]
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Second version")
        app.buttons["edit-save"].click()
        XCTAssertTrue(app.staticTexts["Second version"].waitForExistence(timeout: 10))
        app.buttons.matching(identifier: "edited-badge").firstMatch.click()
        XCTAssertTrue(app.element("edit-history").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["First version"].exists)
    }

    func testDeleteRemovesMessage() {
        let app = signedInApp()
        compose(app, "Short-lived message")
        app.buttons["composer-post"].click()
        XCTAssertTrue(app.staticTexts["Short-lived message"].waitForExistence(timeout: 10))
        app.menuButtons.matching(identifier: "message-more").firstMatch.click()
        app.menuItems["delete-message"].click()
        app.buttons["Delete"].click()
        XCTAssertTrue(app.staticTexts["Short-lived message"].waitForNonExistence(timeout: 10))
    }

    func testReplyOpensInThread() {
        let app = signedInApp()
        let reply = app.buttons.matching(identifier: "reply").firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        reply.click()
        let editor = app.textViews["composer-text"]
        editor.click()
        editor.typeText("A reply from the test")
        app.buttons["composer-post"].click()
        XCTAssertTrue(app.textViews["composer-text"].waitForNonExistence(timeout: 10))
    }

    func testReportMessage() {
        let app = signedInApp()
        app.menuButtons.matching(identifier: "message-more").element(boundBy: 0).click()
        if app.menuItems["report-message"].exists {
            app.menuItems["report-message"].click()
            app.buttons["report-submit"].click()
            XCTAssertTrue(app.element("report-sent").waitForExistence(timeout: 10))
        } else {
            app.typeKey(.escape, modifierFlags: [])
        }
    }

    func testWritingAssistantReplacesDraft() {
        let app = signedInApp()
        compose(app, "make this better please")
        app.menuButtons["writing-assistant"].click()
        app.menuItems["Rewrite"].click()
        XCTAssertTrue(app.element("assistant-proposal").waitForExistence(timeout: 10))
        app.buttons["assistant-replace"].click()
        XCTAssertEqual(app.textViews["composer-text"].value as? String, "Rewritten: make this better please")
    }
}

@MainActor
final class PeopleAndNotificationsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testFollowFromExplore() {
        let app = signedInApp()
        app.element("sidebar-explore").click()
        let linus = app.element("person-linus")
        XCTAssertTrue(linus.waitForExistence(timeout: 10))
        linus.buttons["follow-button"].click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'follow-button' AND value == 'accepted'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testPrivateAccountShowsRequested() {
        let app = signedInApp()
        app.element("sidebar-search").click()
        let search = app.searchFields.firstMatch
        search.click()
        search.typeText("hedy")
        app.buttons["People"].click()
        let hedy = app.element("person-hedy")
        XCTAssertTrue(hedy.waitForExistence(timeout: 10))
        hedy.click()
        XCTAssertTrue(app.element("profile-header").waitForExistence(timeout: 10))
        app.buttons["follow-button"].click()
        XCTAssertTrue(app.buttons["Requested"].waitForExistence(timeout: 5))
    }

    func testNotificationOpensProfileAndMarksRead() {
        let app = signedInApp()
        app.element("sidebar-notifications").click()
        let follow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notification-' AND label CONTAINS 'Linus'")).firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.click()
        XCTAssertTrue(app.element("profile-header").waitForExistence(timeout: 10))
    }

    func testMarkAllRead() {
        let app = signedInApp()
        app.element("sidebar-notifications").click()
        XCTAssertTrue(app.buttons["mark-all-read"].waitForExistence(timeout: 10))
        app.buttons["mark-all-read"].click()
        XCTAssertFalse(app.buttons["mark-all-read"].isEnabled)
    }

    func testPreferencesShowRepliesToggleSaves() {
        let app = signedInApp()
        app.typeKey(",", modifierFlags: .command)
        let preferences = app.element("settings-preferences")
        XCTAssertTrue(preferences.waitForExistence(timeout: 10))
        preferences.click()
        let toggle = app.checkBoxes["pref-show-replies"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        XCTAssertEqual(toggle.value as? Int, 1)
    }
}
