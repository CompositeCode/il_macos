import XCTest

/// Organizations (SPECIFICATION.md 10.5) end to end against the mock API.
@MainActor
final class OrganizationsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testAcceptInvitationAndInviteMember() {
        let app = signedInApp()
        app.element("sidebar-organizations").click()
        let accept = app.buttons["org-accept-Difference Engine Club"]
        XCTAssertTrue(accept.waitForExistence(timeout: 10))
        accept.click()
        XCTAssertTrue(app.element("org-Difference Engine Club").waitForExistence(timeout: 10))
        app.element("org-Analytical Society").click()
        app.radioButtons["Members"].click()
        app.textFields["org-invite-email"].click()
        app.textFields["org-invite-email"].typeText("hedy@example.com")
        app.buttons["org-invite"].click()
        XCTAssertTrue(app.staticTexts["Invitation sent"].waitForExistence(timeout: 10))
    }

    func testOrgTabOnHomeShowsMembersOnlyPosts() {
        let app = signedInApp()
        let tabs = app.radioGroups["timeline-tabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        tabs.radioButtons["Org"].click()
        XCTAssertTrue(app.staticTexts["Society meeting moved to Thursday."].waitForExistence(timeout: 10))
    }
}
