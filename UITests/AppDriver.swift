import XCTest

/// Shared helpers for end-to-end tests against the in-process mock API (SPECIFICATION.md 18).
enum Mock {
    static let password = "correct horse battery staple"
    static let ada = "ada@example.com"
    static let grace = "grace@example.com"
    static let terms = "terms@example.com"
    static let newcomer = "newcomer@example.com"
    static let twoFactorCode = "123456"
    static let recoveryCode = "ABCD-EFGH-IJKL"
}

extension XCTestCase {
    /// Launches the app against the mock API, signed out.
    @MainActor
    func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        // Don't pass -ApplePersistenceIgnoreState: on macOS 26 the app then opens no window at all.
        // -ILUITesting keeps system AutoFill from covering the window and swallowing the next click.
        app.launchArguments = ["-ILMockAPI", "-ILUITesting"]
        app.launch()
        app.activate()
        return app
    }

    @MainActor
    @discardableResult
    func signIn(_ app: XCUIApplication, email: String = Mock.ada, password: String = Mock.password) -> XCUIApplication {
        let field = app.textFields["sign-in-email"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "sign-in form should appear")
        field.click()
        field.typeText(email)
        let secure = app.secureTextFields["sign-in-password"]
        secure.click()
        secure.typeText(password)
        app.buttons["sign-in-submit"].click()
        return app
    }

    @MainActor
    func signedInApp(email: String = Mock.ada) -> XCUIApplication {
        let app = launchApp()
        signIn(app, email: email)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar-home"].waitForExistence(timeout: 10), "main window should appear")
        return app
    }
}

extension XCUIElement {
    /// The first descendant (of any type) with this accessibility identifier.
    func element(_ identifier: String) -> XCUIElement {
        descendants(matching: .any)[identifier].firstMatch
    }
}
