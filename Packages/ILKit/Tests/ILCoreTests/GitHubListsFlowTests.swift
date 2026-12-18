import Foundation
import ILMock
import Testing
@testable import ILCore

/// GitHub-backed lists (SPECIFICATION.md 8.9): organisations, their repositories, and creating a list from one.
/// The mock's responses decode through the generated `GitHubOrg` / `GitHubRepo` types.
@MainActor
struct GitHubListsFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    @Test func organisationsAndTheirRepositories() async throws {
        let session = try await signedIn()
        #expect(try await session.integrations.list().contains { $0.platform == "github" })
        #expect(try await session.lists.repositoryOrgs() == ["analytical-society", "difference-engine-co"])
        let mine = try await session.lists.repositories(org: nil)
        #expect(mine.map(\.fullName) == ["ada-lovelace/notes", "ada-lovelace/poetical-science"])
        let society = try await session.lists.repositories(org: "analytical-society")
        #expect(society.map(\.fullName) == ["analytical-society/minutes", "analytical-society/website", "analytical-society/engine-notes"])
        #expect(society.first { $0.name == "website" }?.hasIssues == false)
        #expect(society.first { $0.name == "engine-notes" }?.isPrivate == true)
    }

    @Test func creatingAListFromAnOrganisationRepository() async throws {
        let session = try await signedIn()
        let repo = try #require(try await session.lists.repositories(org: "analytical-society").first { $0.name == "minutes" })
        let list = try await session.lists.createRepositoryList(title: "Society minutes", owner: repo.owner, repo: repo.name,
                                                                visibility: "private", folderID: nil)
        #expect(list.isGitHub)
        #expect(try await session.lists.list(list.id).fields.map(\.key) == ["title", "number", "state", "url"])
    }

    @Test func withoutAGitHubAccountThePickerIsRefused() async throws {
        let session = try await signedIn("linus@example.com")
        await #expect(throws: ILError.self) { try await session.lists.repositoryOrgs() }
    }
}
