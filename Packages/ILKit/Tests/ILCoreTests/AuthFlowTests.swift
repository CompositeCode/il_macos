import Foundation
import ILAPI
import ILMock
import Testing
@testable import ILCore

@MainActor
struct AuthFlowTests {
    let mock = MockInterlinedList()

    func manager() -> AccountManager { AccountManager(environment: mock.environment()) }

    @Test func signInWithoutTwoFactor() async throws {
        let manager = manager()
        let outcome = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        guard case .signedIn = outcome else { Issue.record("expected signed in, got \(outcome)"); return }
        #expect(manager.active?.handle == "ada")
        #expect(manager.accounts.count == 1)
        #expect(manager.active?.capabilities?.can.postMessage == true)
        #expect(manager.active?.plan?.plan == .standard)
        #expect(manager.active?.settings?.resolved.messageSoftLimit == 666)
    }

    @Test func wrongPasswordShowsTheServerMessage() async {
        let manager = manager()
        await #expect(throws: ILError.self) {
            _ = try await manager.signIn(email: MockAccounts.ada, password: "nope")
        }
        do {
            _ = try await manager.signIn(email: MockAccounts.ada, password: "nope")
        } catch let error as ILError {
            #expect(error.code == "invalid_credentials")
            #expect(error.message == "That email and password don't match.")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func twoFactorWithCodeAndRecoveryCode() async throws {
        let manager = manager()
        let first = try await manager.signIn(email: MockAccounts.mfa, password: MockAccounts.password)
        guard case .twoFactorRequired(let ticket, let methods, _) = first else { Issue.record("expected 2FA"); return }
        #expect(methods.contains("totp"))
        await #expect(throws: ILError.self) {
            _ = try await manager.verifyTwoFactor(ticket: ticket, code: "000000", recoveryCode: nil)
        }
        let done = try await manager.verifyTwoFactor(ticket: ticket, code: MockAccounts.twoFactorCode, recoveryCode: nil)
        guard case .signedIn = done else { Issue.record("expected signed in"); return }
        #expect(manager.active?.handle == "grace")

        let again = try await manager.signIn(email: MockAccounts.mfa, password: MockAccounts.password)
        guard case .twoFactorRequired(let second, _, _) = again else { Issue.record("expected 2FA"); return }
        _ = try await manager.verifyTwoFactor(ticket: second, code: nil, recoveryCode: MockAccounts.recoveryCode)
        #expect(manager.accounts.count == 1, "signing the same account in again replaces it")
    }

    @Test func termsGateThenAcceptance() async throws {
        let manager = manager()
        _ = try await manager.signIn(email: MockAccounts.terms, password: MockAccounts.password)
        let session = try #require(manager.active)
        #expect(session.needsTermsAcceptance)
        #expect(session.plan?.upgradeUrl != nil, "Free accounts get an upgrade link")
        try await manager.acceptTerms(session)
        #expect(!session.needsTermsAcceptance)
    }

    @Test func handleClaim() async throws {
        let manager = manager()
        _ = try await manager.signIn(email: MockAccounts.newcomer, password: MockAccounts.password)
        let session = try #require(manager.active)
        #expect(session.needsHandle)
        #expect(await manager.isHandleAvailable("ada", in: session) == false)
        #expect(await manager.isHandleAvailable("newcomer", in: session) == true)
        await #expect(throws: ILError.self) { try await manager.claimHandle("ada", in: session) }
        try await manager.claimHandle("newcomer", in: session)
        #expect(session.handle == "newcomer")
        #expect(!session.needsHandle)
    }

    @Test func signUpRequiresTermsAndThenClaimsHandle() async throws {
        let manager = manager()
        await #expect(throws: ILError.self) {
            _ = try await manager.signUp(email: "x@example.com", password: "short", displayName: "X", acceptedTermsVersion: Terms.bundledVersion)
        }
        _ = try await manager.signUp(email: "new@example.com", password: "a long enough password", displayName: "New Person",
                                     acceptedTermsVersion: Terms.bundledVersion)
        let session = try #require(manager.active)
        #expect(!session.needsTermsAcceptance)
        #expect(session.needsHandle)
        #expect(!session.me.emailVerified)
        #expect(session.capabilities?.can.postMessage == false)
    }

    @Test func expiredAccessTokenIsRefreshedOnceAndPersisted() async throws {
        let manager = manager()
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let session = try #require(manager.active)
        let before = await session.tokens.current
        mock.expireAccessTokens()
        // Several concurrent requests share one refresh (refresh tokens are single use).
        async let a = session.client.getMe().ok.body.json
        async let b = session.client.getMePlan().ok.body.json
        async let c = session.client.getNotificationsUnreadCount().ok.body.json
        let (me, _, _) = try await (a, b, c)
        #expect(me.handle == "ada")
        let after = await session.tokens.current
        #expect(after.accessToken != before.accessToken)
        let stored = try manager.environment.credentials.loadAccounts().first
        #expect(stored?.tokens == after, "the rotated pair is persisted before use")
    }

    @Test func multipleAccountsAndSignOut() async throws {
        let manager = manager()
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        _ = try await manager.signIn(email: MockAccounts.terms, password: MockAccounts.password)
        #expect(manager.accounts.count == 2)
        #expect(manager.active?.handle == "terry")
        let ada = try #require(manager.accounts.first { $0.handle == "ada" })
        await manager.switchTo(accountID: ada.id)
        #expect(manager.active?.handle == "ada")
        await manager.signOut(accountID: ada.id)
        #expect(manager.accounts.count == 1)
        #expect(manager.active?.handle == "terry")
    }
}
