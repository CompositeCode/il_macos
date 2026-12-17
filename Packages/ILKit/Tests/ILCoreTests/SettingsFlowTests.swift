import Foundation
import ILMock
import Testing
@testable import ILCore

/// Settings (Phase 6), the Blog reader and step-up against the mock API.
@MainActor
struct SettingsFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        let outcome = try await manager.signIn(email: email, password: MockAccounts.password)
        if case .twoFactorRequired(let ticket, _, _) = outcome {
            _ = try await manager.verifyTwoFactor(ticket: ticket, code: MockAccounts.twoFactorCode, recoveryCode: nil)
        }
        return try #require(manager.active)
    }

    @Test func profileEmailAndPassword() async throws {
        let session = try await signedIn()
        let me = try await session.profileService.update(bio: "New bio", pronouns: "she/her", location: "London", links: ["https://example.com"])
        #expect(me.bio == "New bio")
        let email = try await session.account.changeEmail("ada@new.example.com")
        #expect(email.pendingEmail == "ada@new.example.com")
        await #expect(throws: ILError.self) { try await session.account.changePassword(current: "wrong", new: "another long password") }
        try await session.account.changePassword(current: MockAccounts.password, new: "another long password")
    }

    @Test func twoFactorEnrollmentShowsRecoveryCodesOnce() async throws {
        let session = try await signedIn()
        #expect(try await session.account.email().mfaEnabled == false)
        let enrollment = try await session.account.startTotp()
        #expect(enrollment.otpauthURI.hasPrefix("otpauth://"))
        let codes = try await session.account.confirmTotp(code: MockAccounts.twoFactorCode)
        #expect(codes.count == 10)
        #expect(try await session.account.email().mfaEnabled == true)
        try await session.account.disableTotp(code: MockAccounts.twoFactorCode, recoveryCode: nil)
        #expect(try await session.account.email().mfaEnabled == false)
    }

    @Test func stepUpGuardsTokensWebhooksAndDeletion() async throws {
        let noMFA = try await signedIn()
        do {
            _ = try await noMFA.developer.createToken(name: "CLI", scopes: ["documents:read"], days: 30)
            Issue.record("expected mfa_not_enabled")
        } catch let error as ILError {
            #expect(error.code == "mfa_not_enabled")
        }

        let grace = try await signedIn(MockAccounts.mfa)
        do {
            _ = try await grace.developer.createToken(name: "CLI", scopes: ["documents:read"], days: 30)
            Issue.record("expected reauthentication_required")
        } catch let error as ILError {
            #expect(error.isReauthenticationRequired)
        }
        await #expect(throws: ILError.self) { try await grace.stepUp.reauthenticate(code: "000000", recoveryCode: nil) }
        try await grace.stepUp.reauthenticate(code: MockAccounts.twoFactorCode, recoveryCode: nil)
        let secret = try await grace.developer.createToken(name: "CLI on this Mac", scopes: ["documents:read", "documents:write"], days: 90)
        #expect(secret.hasPrefix("ilp_"))
        let tokens = try await grace.developer.tokens()
        #expect(tokens.map(\.name) == ["CLI on this Mac"])
        try await grace.developer.revokeToken(tokens[0].id)
        #expect(try await grace.developer.tokens().isEmpty)

        let hookSecret = try await grace.developer.createWebhook(url: "https://example.com/hook", events: ["message.created"])
        #expect(!hookSecret.isEmpty)
        let hook = try #require(try await grace.developer.webhooks().first)
        try await grace.developer.setWebhookPaused(hook.id, true)
        #expect(try await grace.developer.webhooks().first?.status == "paused")
        try await grace.developer.testWebhook(hook.id)
        #expect(try await grace.developer.rotateSecret(hook.id) == "whsec_rotated")
        try await grace.developer.deleteWebhook(hook.id)

        let scheduled = try await grace.account.requestDeletion(reason: "testing")
        #expect(scheduled != nil)
        try await grace.account.cancelDeletion()
    }

    @Test func sessionsAndSubscriptionPortal() async throws {
        let session = try await signedIn()
        let devices = try await session.account.devices()
        #expect(devices.first?.kind == "macos")
        try await session.account.revokeOtherSessions()
        #expect(try await session.account.subscriptionPortalURL(returnURL: "interlinedlist://settings") != nil)
    }

    @Test func notificationMatrixSavesEveryCategory() async throws {
        let session = try await signedIn()
        var matrix = try await session.notificationPreferences.load()
        #expect(matrix.count == 22)
        matrix["message.dig"]?.inApp = false
        matrix["social.follow"]?.email = "immediate"
        let saved = try await session.notificationPreferences.save(matrix)
        #expect(saved["message.dig"]?.inApp == false)
        #expect(saved["social.follow"]?.email == "immediate")
        #expect(saved.count == 22)
    }

    @Test func exportAndImportJobs() async throws {
        let session = try await signedIn()
        var events: [String] = []
        session.hub.listen("export.") { events.append($0.type) }
        let id = try await session.data.startExport(kinds: ["messages", "follows"], format: "json", scope: "mine")
        let job = try await session.data.export(id)
        #expect(job.status == "ready")
        #expect(job.downloadURL != nil)
        #expect(try await session.data.exports().map(\.id) == [id])
        #expect(await eventually { events.contains("export.ready") })

        let upload = try await session.media.upload(Data("a,b\n1,2".utf8), filename: "rows.csv", contentType: "text/csv", purpose: "import")
        let importID = try await session.data.startImport(kind: "list_csv", mediaID: upload)
        #expect(try await session.data.importJob(importID).status == "done")
    }

    @Test func blogReader() async throws {
        let session = try await signedIn()
        let official = try await session.blog.official()
        #expect(official.first?.title == "Introducing InterlinedList for Mac")
        let (post, markdown) = try await session.blog.officialPost(official[0].slug)
        #expect(post.slug == "mac-app")
        #expect(markdown.contains("Mac app"))
        let mine = try await session.blog.member(id: session.id, handle: session.handle, displayName: session.me.displayName)
        #expect(mine.first?.authorHandle == "ada")
        let (_, body) = try await session.blog.memberPost(handle: "ada", slug: mine[0].slug)
        #expect(!body.isEmpty)
        try await session.blog.subscribe(blog: "ada", email: "reader@example.com")
    }
}
