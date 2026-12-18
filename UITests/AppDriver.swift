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
        app.launchArguments = ["-ILMockAPI", "-ILUITesting", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
        // On the CI runner (a fresh VM), SwiftUI sometimes launches without opening the main window.
        // Open it the way a person would, so the tests exercise the app rather than the runner.
        // The first launch on a fresh runner can ignore the first request too, so try a few times.
        for _ in 0..<3 where !app.windows.firstMatch.waitForExistence(timeout: 5) {
            app.activate()
            app.menuBars.menuBarItems["File"].click()
            app.menuBars.menuItems["New"].hover()
            app.menuBars.menuItems["New InterlinedList Window"].click()
        }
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
