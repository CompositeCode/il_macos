import XCTest

/// Direct messages end to end against the mock API (SPECIFICATION.md 9, 18). Ada is seeded with a
/// one-to-one conversation with Grace and the "Science Club" group with Grace and Linus.
@MainActor
final class DirectMessagesUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    // MARK: Helpers

    private func openDirectMessages(_ app: XCUIApplication) {
        let entry = app.element("sidebar-messages-dm")
        XCTAssertTrue(entry.waitForExistence(timeout: 10), "the sidebar should have a Direct Messages entry")
        entry.click()
        XCTAssertTrue(app.element("dm-screen").waitForExistence(timeout: 10))
    }

    private func openConversation(_ app: XCUIApplication, _ title: String) {
        let row = app.element("dm-conversation-\(title)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(title) should be in the inbox")
        row.click()
        XCTAssertTrue(app.textViews["dm-composer-text"].waitForExistence(timeout: 10))
    }

    private func send(_ app: XCUIApplication, _ text: String) {
        let composer = app.textViews["dm-composer-text"]
        composer.click()
        composer.typeText(text)
        composer.typeKey(.return, modifierFlags: []) // ↩ sends
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 10), "the sent message should appear")
    }

    private func chooseOption(_ app: XCUIApplication, _ identifier: String) {
        let options = app.element("dm-options")
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        options.click()
        let item = app.menuItems[identifier]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
    }

    private func messageMenu(_ app: XCUIApplication, on text: String, choose identifier: String) {
        let message = app.staticTexts[text]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        message.rightClick()
        let item = app.menuItems[identifier]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(identifier) should be in the message menu")
        item.click()
    }

    private func showFolder(_ app: XCUIApplication, _ title: String) {
        let picker = app.element("dm-folder")
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.radioButtons[title].click()
    }

    // MARK: Tests

    func testInboxListsSeededConversations() {
        let app = signedInApp()
        openDirectMessages(app)
        XCTAssertTrue(app.element("dm-conversation-Grace Hopper").waitForExistence(timeout: 10))
        XCTAssertEqual(app.element("dm-conversation-Grace Hopper").value as? String, "unread")
        XCTAssertTrue(app.element("dm-conversation-Science Club").exists)

        let search = app.textFields["dm-search"]
        search.click()
        search.typeText("science")
        XCTAssertTrue(app.element("dm-conversation-Science Club").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("dm-conversation-Grace Hopper").exists, "search filters by name")
    }

    func testOpenConversationMarksReadAndShowsSeen() {
        let app = signedInApp()
        openDirectMessages(app)
        openConversation(app, "Grace Hopper")
        XCTAssertTrue(app.staticTexts["Let me know what you think of section two."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("dm-seen").waitForExistence(timeout: 5), "Grace has read Ada's last message")
        let row = app.element("dm-conversation-Grace Hopper")
        let read = NSPredicate(format: "value == 'read'")
        expectation(for: read, evaluatedWith: row)
        waitForExpectations(timeout: 10)
    }

    func testSendWithReturnAndNewlineWithShiftReturn() {
        let app = signedInApp()
        openDirectMessages(app)
        openConversation(app, "Grace Hopper")
        send(app, "Section two is excellent.")

        let composer = app.textViews["dm-composer-text"]
        composer.click()
        composer.typeText("First line")
        composer.typeKey(.return, modifierFlags: .shift) // ⇧↩ adds a line
        composer.typeText("Second line")
        XCTAssertEqual(composer.value as? String, "First line\nSecond line", "⇧↩ shouldn't send")
        composer.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["First line\nSecond line"].waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, "")
    }

    func testEditWithinWindowReactAndReply() {
        let app = signedInApp()
        openDirectMessages(app)
        openConversation(app, "Grace Hopper")
        send(app, "Draft thought")

        messageMenu(app, on: "Draft thought", choose: "dm-message-edit")
        let editor = app.textViews["dm-edit-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("dm-edit-countdown").exists, "the edit sheet counts down the 15 minutes")
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Final thought")
        app.buttons["dm-edit-save"].click()
        XCTAssertTrue(app.staticTexts["Final thought"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("dm-message-edited").exists)

        messageMenu(app, on: "Let me know what you think of section two.", choose: "dm-react-👍")
        let reaction = app.buttons["dm-reaction-👍"]
        XCTAssertTrue(reaction.waitForExistence(timeout: 10))
        XCTAssertEqual(reaction.value as? String, "yours")
        reaction.click() // toggles mine off; it was the only one, so the chip goes away
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: reaction)
        waitForExpectations(timeout: 10)

        messageMenu(app, on: "Let me know what you think of section two.", choose: "dm-message-reply")
        XCTAssertTrue(app.element("dm-reply-preview").waitForExistence(timeout: 5))
        send(app, "Replying with a quote")
        XCTAssertTrue(app.element("dm-message-quote").waitForExistence(timeout: 5))
    }

    func testOlderMessagesCantBeEdited() {
        let app = signedInApp()
        openDirectMessages(app)
        openConversation(app, "Grace Hopper")
        let old = app.staticTexts["Yes, reading them tonight."]
        XCTAssertTrue(old.waitForExistence(timeout: 10))
        old.rightClick()
        XCTAssertTrue(app.menuItems["dm-message-reply"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.menuItems["dm-message-edit"].exists, "the edit item disappears after 15 minutes")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testDeleteForMeAndRestoreFromTrash() {
        let app = signedInApp()
        openDirectMessages(app)
        openConversation(app, "Grace Hopper")
        let text = "Did you get my notes on the compiler?"
        messageMenu(app, on: text, choose: "dm-message-delete")
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.staticTexts[text])
        waitForExpectations(timeout: 10)

        showFolder(app, "Trash")
        let restore = app.buttons["dm-restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[text].exists, "the deleted message is in Trash")
        restore.click()
        expectation(for: gone, evaluatedWith: app.buttons["dm-restore"].firstMatch)
        waitForExpectations(timeout: 10)

        showFolder(app, "Inbox")
        openConversation(app, "Grace Hopper")
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 10), "restored messages return to the conversation")
    }

    func testStartOneToOneOpensTheExistingConversation() {
        let app = signedInApp()
        openDirectMessages(app)
        app.element("dm-new").click()
        let search = app.textFields["dm-recipient-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("grace")
        let grace = app.element("dm-recipient-grace")
        XCTAssertTrue(grace.waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("dm-recipient-hedy").exists, "people who don't accept messages aren't offered")
        grace.click()
        app.buttons["dm-start"].click()
        XCTAssertTrue(app.staticTexts["Let me know what you think of section two."].waitForExistence(timeout: 10))
        XCTAssertEqual(app.element("dm-conversation-title").label, "Grace Hopper")
    }

    func testStartGroupWithName() {
        let app = signedInApp()
        openDirectMessages(app)
        app.element("dm-new").click()
        let search = app.textFields["dm-recipient-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("dm-recipient-grace").waitForExistence(timeout: 5))
        app.element("dm-recipient-grace").click()
        XCTAssertTrue(app.element("dm-recipient-linus").waitForExistence(timeout: 5))
        app.element("dm-recipient-linus").click()
        let name = app.textFields["dm-group-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "a group name is offered once two people are picked")
        name.click()
        name.typeText("Lab Notes")
        XCTAssertEqual(app.buttons["dm-start"].title, "Start Group")
        app.buttons["dm-start"].click()
        XCTAssertTrue(app.element("dm-conversation-Lab Notes").waitForExistence(timeout: 10))
        send(app, "Welcome to the lab.")
    }

    func testRenameMuteReportAndLeaveGroup() {
        let app = signedInApp()
        openDirectMessages(app)
        openConversation(app, "Science Club")

        chooseOption(app, "dm-rename")
        let field = app.textFields["dm-rename-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Chemistry Club")
        app.buttons["dm-rename-save"].click()
        XCTAssertTrue(app.element("dm-conversation-Chemistry Club").waitForExistence(timeout: 10))

        chooseOption(app, "dm-mute")
        options(app, expect: "Unmute")

        chooseOption(app, "dm-report")
        let reasons = app.element("dm-report-reason")
        XCTAssertTrue(reasons.waitForExistence(timeout: 5))
        for title in ["Spam", "Harassment or bullying", "Hateful conduct", "Illegal content", "Something else"] {
            XCTAssertTrue(reasons.radioButtons[title].exists, "\(title) is a DM report reason")
        }
        reasons.radioButtons["Harassment or bullying"].click()
        app.buttons["dm-report-submit"].click()
        XCTAssertTrue(app.element("dm-report-sent").waitForExistence(timeout: 10))
        app.buttons["Done"].click()

        chooseOption(app, "dm-leave")
        let confirm = app.buttons["dm-leave-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.element("dm-conversation-Chemistry Club"))
        waitForExpectations(timeout: 10)

        showFolder(app, "Trash")
        XCTAssertTrue(app.element("dm-conversation-Chemistry Club").waitForExistence(timeout: 10), "left conversations move to Trash")
    }

    /// Opens the options menu and checks an item's title, then closes the menu.
    private func options(_ app: XCUIApplication, expect title: String) {
        app.element("dm-options").click()
        XCTAssertTrue(app.menuItems[title].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
    }
}
