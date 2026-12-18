import Foundation
import ILMock
import Testing
@testable import ILCore

/// Organizations (SPECIFICATION.md 10.5) against the mock API.
@MainActor
struct OrganizationsFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        let outcome = try await manager.signIn(email: email, password: MockAccounts.password)
        if case .twoFactorRequired(let ticket, _, _) = outcome {
            _ = try await manager.verifyTwoFactor(ticket: ticket, code: MockAccounts.twoFactorCode, recoveryCode: nil)
        }
        return try #require(manager.active)
    }

    @Test func capabilitiesListActiveOrgsOnly() async throws {
        let session = try await signedIn()
        #expect(session.organizations.map(\.name) == ["Analytical Society"])
        let all = try await session.orgs.list()
        #expect(all.contains { $0.name == "Difference Engine Club" && $0.isInvitation })
    }

    @Test func acceptInvitationAndLeave() async throws {
        let session = try await signedIn()
        let club = try #require(try await session.orgs.list().first { $0.isInvitation })
        let accepted = try await session.orgs.accept(club.id)
        #expect(!accepted.isInvitation)
        await session.reload()
        #expect(session.organizations.count == 2)
        try await session.orgs.remove(club.id, member: session.id)
        #expect(!(try await session.orgs.list().contains { $0.id == club.id }))
    }

    @Test func orgPostsAreMembersOnly() async throws {
        let ada = try await signedIn()
        let society = try #require(ada.organizations.first)
        var request = ComposeRequest(content: "Members only update")
        request.visibility = "org"
        request.orgID = society.id
        let posted = try await ada.messages.compose(request)
        #expect(posted.orgID == society.id)
        let feed = try await ada.orgs.feed(society.id)
        #expect(feed.items.map(\.content).contains("Members only update"))
        #expect(feed.items.map(\.content).contains("Society meeting moved to Thursday."))

        var missing = ComposeRequest(content: "no org")
        missing.visibility = "org"
        do { _ = try await ada.messages.compose(missing); Issue.record("expected org_id_required") }
        catch let error as ILError { #expect(error.code == "org_id_required") }

        let linusManager = AccountManager(environment: mock.environment())
        _ = try await linusManager.signIn(email: "linus@example.com", password: MockAccounts.password)
        let linus = try #require(linusManager.active)
        let everything = try await linus.messages.timeline(.everything)
        #expect(!everything.items.contains { $0.content == "Members only update" })
        await #expect(throws: ILError.self) { _ = try await linus.orgs.feed(society.id) }
    }

    @Test func adminsInviteChangeRolesAndKeepOneAdmin() async throws {
        let ada = try await signedIn()
        let society = try #require(ada.organizations.first)
        try await ada.orgs.invite(society.id, email: "linus@example.com", role: "member")
        var members = try await ada.orgs.members(society.id)
        let linus = try #require(members.first { $0.handle == "linus" })
        #expect(linus.membershipStatus == "pending")
        do { try await ada.orgs.setRole(society.id, member: ada.id, role: "member"); Issue.record("expected last_org_admin") }
        catch let error as ILError { #expect(error.code == "last_org_admin") }
        let grace = try #require(members.first { $0.handle == "grace" })
        try await ada.orgs.setRole(society.id, member: grace.userID, role: "org_admin")
        members = try await ada.orgs.members(society.id)
        #expect(members.first { $0.handle == "grace" }?.role == "org_admin")
        let renamed = try await ada.orgs.update(society.id, name: "Analytical Society of London", description: "Engines")
        #expect(renamed.name == "Analytical Society of London")
        let created = try await ada.orgs.create(name: "Poetical Science")
        #expect(created.isAdmin)
        #expect(try await ada.orgs.subscriptionManageURL(created.id) != nil)
    }
}
