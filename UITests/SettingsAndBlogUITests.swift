import XCTest

/// Settings (Phase 6) and the Blog reader end to end against the mock API.
@MainActor
final class SettingsAndBlogUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func openSettings(_ app: XCUIApplication, _ section: String) {
        app.typeKey(",", modifierFlags: .command)
        let item = app.element("settings-\(section)")
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.click()
    }

    func testTwoFactorSetupShowsRecoveryCodes() {
        let app = signedInApp()
        openSettings(app, "account")
        app.buttons["totp-setup"].click()
        XCTAssertTrue(app.element("totp-secret").waitForExistence(timeout: 10))
        app.textFields["totp-code"].click()
        app.textFields["totp-code"].typeText(Mock.twoFactorCode)
        app.buttons["totp-confirm"].click()
        XCTAssertTrue(app.element("recovery-codes").waitForExistence(timeout: 10))
        app.checkBoxes["recovery-saved"].click()
        app.buttons["Done"].click()
    }

    func testTokenCreationAsksForStepUp() {
        let app = signedInApp(email: Mock.grace) // has two-factor
        openSettings(app, "developer")
        app.textFields["token-name"].click()
        app.textFields["token-name"].typeText("CLI")
        app.buttons["For a sync app or CLI"].click()
        app.buttons["token-create"].click()
        let code = app.textFields["step-up-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.click()
        code.typeText(Mock.twoFactorCode)
        app.buttons["step-up-confirm"].click()
        XCTAssertTrue(app.element("revealed-secret").waitForExistence(timeout: 10))
    }

    func testExportStarts() {
        let app = signedInApp()
        openSettings(app, "data")
        app.buttons["export-start"].click()
        XCTAssertTrue(app.buttons["Get Link"].waitForExistence(timeout: 10))
    }

    func testOfficialBlogReader() {
        let app = signedInApp()
        app.element("sidebar-blog").click()
        XCTAssertTrue(app.element("blog-reader").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Introducing InterlinedList for Mac"].exists)
    }
}
