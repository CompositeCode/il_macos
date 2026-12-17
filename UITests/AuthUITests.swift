import XCTest

@MainActor
final class AuthUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testSignInShowsHomeTimeline() {
        let app = signedInApp()
        XCTAssertTrue(app.staticTexts["Notes on the Analytical Engine, part one."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("mock-api-badge").exists)
    }

    func testWrongPasswordShowsServerMessage() {
        let app = launchApp()
        signIn(app, password: "wrong password")
        XCTAssertTrue(app.element("error-banner").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["That email and password don't match."].exists)
    }

    func testTwoFactorWithCode() {
        let app = launchApp()
        signIn(app, email: Mock.grace)
        let code = app.textFields["two-factor-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.click()
        code.typeText(Mock.twoFactorCode) // six digits submit automatically
        XCTAssertTrue(app.element("sidebar-home").waitForExistence(timeout: 10))
    }

    func testTwoFactorWithRecoveryCode() {
        let app = launchApp()
        signIn(app, email: Mock.grace)
        XCTAssertTrue(app.element("use-recovery-code").waitForExistence(timeout: 10))
        app.element("use-recovery-code").click()
        let code = app.textFields["two-factor-code"]
        code.click()
        code.typeText(Mock.recoveryCode)
        app.buttons["two-factor-submit"].click()
        XCTAssertTrue(app.element("sidebar-home").waitForExistence(timeout: 10))
    }

    func testTermsGateMustBeAcceptedFirst() {
        let app = launchApp()
        signIn(app, email: Mock.terms)
        XCTAssertTrue(app.element("terms-gate").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["terms-continue"].isEnabled)
        app.checkBoxes["terms-agree"].click()
        app.buttons["terms-continue"].click()
        XCTAssertTrue(app.element("sidebar-home").waitForExistence(timeout: 10))
    }

    func testNewAccountClaimsHandle() {
        let app = launchApp()
        signIn(app, email: Mock.newcomer)
        let field = app.textFields["handle-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("ada")
        XCTAssertTrue(app.element("handle-taken").waitForExistence(timeout: 5))
        field.typeKey("a", modifierFlags: .command)
        field.typeText("newcomer_1")
        XCTAssertTrue(app.element("handle-available").waitForExistence(timeout: 5))
        app.buttons["handle-claim"].click()
        XCTAssertTrue(app.element("sidebar-home").waitForExistence(timeout: 10))
    }

    func testSignUpRequiresTermsThenClaimsHandle() {
        let app = launchApp()
        let showSignUp = app.buttons["show-sign-up"]
        XCTAssertTrue(showSignUp.waitForExistence(timeout: 10))
        showSignUp.click()
        app.textFields["sign-up-name"].click()
        app.textFields["sign-up-name"].typeText("Mary Somerville")
        app.textFields["sign-up-email"].click()
        app.textFields["sign-up-email"].typeText("mary@example.com")
        app.secureTextFields["sign-up-password"].click()
        app.secureTextFields["sign-up-password"].typeText("a very long password")
        XCTAssertFalse(app.buttons["sign-up-submit"].isEnabled, "terms must be accepted first")
        app.checkBoxes["sign-up-terms"].click()
        app.buttons["sign-up-submit"].click()
        XCTAssertTrue(app.textFields["handle-field"].waitForExistence(timeout: 10))
    }

    func testForgotPassword() {
        let app = launchApp()
        let link = app.buttons["Forgot your password?"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.click()
        app.textFields["reset-email"].click()
        app.textFields["reset-email"].typeText(Mock.ada)
        app.buttons["reset-submit"].click()
        XCTAssertTrue(app.element("reset-sent").waitForExistence(timeout: 10))
    }

    func testSignOut() {
        let app = signedInApp()
        app.element("account-switcher").click()
        app.menuItems["sign-out"].click()
        XCTAssertTrue(app.textFields["sign-in-email"].waitForExistence(timeout: 10))
    }
}
