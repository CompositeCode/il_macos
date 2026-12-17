import Foundation
import ILAPI
import Observation

/// Terms of Service and EULA (SPECIFICATION.md 5.1, "Terms acceptance").
public enum Terms {
    /// The version shown at sign-up. The API has no public endpoint for the current version yet
    /// (17.6, A-20); if the terms have changed since this build, `me.needs_terms_acceptance`
    /// brings the gate back straight after sign-up with the server's `terms_version`.
    public static let bundledVersion = "2026-12-07"
    public static let termsURL = URL(string: "https://interlinedlist.com/terms")!
    public static let eulaURL = URL(string: "https://interlinedlist.com/eula")!
}

public enum SignInOutcome: Sendable, Equatable {
    case signedIn(accountID: String)
    case twoFactorRequired(ticket: String, methods: [String], expiresIn: Int)
    case noAccess(helpURL: URL?)
}

/// Owns every account signed in on this Mac (up to 5) and the active session (SPECIFICATION.md 5).
@MainActor
@Observable
public final class AccountManager {
    public static let maxAccounts = 5

    public let environment: APIEnvironment
    public private(set) var accounts: [StoredAccount] = []
    public private(set) var active: Session?
    public private(set) var isRestoring = true

    @ObservationIgnored private var sessions: [String: Session] = [:]

    public init(environment: APIEnvironment) {
        self.environment = environment
    }

    public var deviceLabel: String {
        let name = Host.current().localizedName ?? "Mac"
        return String("InterlinedList for Mac on \(name)".prefix(80))
    }

    public var canAddAccount: Bool { accounts.count < Self.maxAccounts }

    // MARK: - Restore

    /// Loads stored accounts and opens the most recently used one.
    public func restore() async {
        defer { isRestoring = false }
        accounts = (try? environment.credentials.loadAccounts()) ?? []
        let lastID = UserDefaults.standard.string(forKey: "activeAccountID")
        guard let account = accounts.first(where: { $0.id == lastID }) ?? accounts.first else { return }
        await open(account)
    }

    // MARK: - Sign in

    public func signIn(email: String, password: String) async throws -> SignInOutcome {
        let result: Schemas.LoginResult
        do {
            result = try await environment.publicClient().postAuthLogin(body: .json(.init(
                clientKind: .macos, deviceLabel: deviceLabel, email: email, password: password
            ))).ok.body.json
        } catch {
            throw ILError.from(error)
        }
        if let challenge = result.value2 {
            return .twoFactorRequired(
                ticket: challenge.mfaTicket,
                methods: challenge.methods.map(\.rawValue),
                expiresIn: challenge.expiresIn
            )
        }
        if let none = result.value3 {
            return .noAccess(helpURL: URL(string: none.helpUrl))
        }
        guard let signedIn = result.value1 else {
            throw ILError(kind: .decoding, message: "Sign-in returned an unexpected answer.")
        }
        let id = try await completeSignIn(
            token: signedIn.token, refreshToken: signedIn.refreshToken,
            expiresAt: signedIn.expiresAt, me: signedIn.me
        )
        return .signedIn(accountID: id)
    }

    public func verifyTwoFactor(ticket: String, code: String?, recoveryCode: String?) async throws -> SignInOutcome {
        let verified: Schemas.MfaVerifyResult
        do {
            verified = try await environment.publicClient().postAuthMfaVerify(body: .json(.init(
                clientKind: .macos, code: code, deviceLabel: deviceLabel,
                mfaTicket: ticket, recoveryCode: recoveryCode
            ))).ok.body.json
        } catch {
            throw ILError.from(error)
        }
        if let none = verified.value2 { return .noAccess(helpURL: URL(string: none.helpUrl)) }
        guard let result = verified.value1 else {
            throw ILError(kind: .decoding, message: "Two-factor verification returned an unexpected answer.")
        }
        let id = try await completeSignIn(
            token: result.token, refreshToken: result.refreshToken,
            expiresAt: result.expiresAt, me: result.me
        )
        return .signedIn(accountID: id)
    }

    public func signUp(email: String, password: String, displayName: String, acceptedTermsVersion: String) async throws -> String {
        let result: Schemas.SignUpResult
        do {
            result = try await environment.publicClient().postAuthSignup(body: .json(.init(
                acceptedTermsVersion: acceptedTermsVersion, clientKind: .macos,
                deviceLabel: deviceLabel, displayName: displayName, email: email, password: password
            ))).created.body.json
        } catch {
            throw ILError.from(error)
        }
        guard let value = result.value1 else {
            throw ILError(kind: .decoding, message: "Sign-up returned an unexpected answer.")
        }
        return try await completeSignIn(
            token: value.token, refreshToken: value.refreshToken,
            expiresAt: value.expiresAt, me: value.me
        )
    }

    public func requestPasswordReset(email: String) async throws {
        do {
            _ = try await environment.publicClient().postAuthPasswordForgot(body: .json(.init(email: email))).accepted
        } catch {
            throw ILError.from(error)
        }
    }

    private func completeSignIn(token: String, refreshToken: String, expiresAt: String, me: Schemas.Me) async throws -> String {
        if accounts.first(where: { $0.id == me.id }) == nil, !canAddAccount {
            throw ILError(kind: .unexpected, message: "You can stay signed in to up to \(Self.maxAccounts) accounts on this Mac.")
        }
        let account = StoredAccount(
            id: me.id, handle: me.handle, displayName: me.displayName,
            avatarURL: me.avatarUrl.flatMap(URL.init(string:)),
            tokens: TokenPair(
                accessToken: token, refreshToken: refreshToken,
                expiresAt: ISO8601.date(expiresAt) ?? .now.addingTimeInterval(30 * 24 * 3600)
            )
        )
        try environment.credentials.save(account)
        accounts = (try? environment.credentials.loadAccounts()) ?? [account]
        if let existing = sessions.removeValue(forKey: account.id) { await existing.stop() }
        await open(account, me: me)
        return account.id
    }

    // MARK: - Sessions

    private func open(_ account: StoredAccount, me: Schemas.Me? = nil) async {
        if let session = sessions[account.id] {
            activate(session)
            return
        }
        let environment = environment
        let store = environment.credentials
        let tokens = TokenProvider(
            tokens: account.tokens,
            refresh: { try await environment.refresh($0) },
            persist: { pair in
                var updated = account
                updated.tokens = pair
                try? store.save(updated)
            }
        )
        let client = environment.client(tokens: tokens)
        let profile: Schemas.Me
        if let me {
            profile = me
        } else {
            do {
                profile = try await client.getMe().ok.body.json
            } catch {
                let failure = ILError.from(error)
                if failure.isUnauthenticated || failure.isSubscriptionRequired {
                    try? store.remove(accountID: account.id)
                    accounts.removeAll { $0.id == account.id }
                }
                return
            }
        }
        let session = Session(
            me: profile, client: client, tokens: tokens,
            realtime: environment.realtime(client, tokens),
            uploader: environment.uploader
        )
        sessions[account.id] = session
        activate(session)
        await session.start()
    }

    private func activate(_ session: Session) {
        active = session
        UserDefaults.standard.set(session.id, forKey: "activeAccountID")
    }

    public func switchTo(accountID: String) async {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        await open(account)
    }

    // MARK: - Sign out

    /// Signs this account out on this Mac (or every native device with `everywhere`) and forgets it.
    public func signOut(accountID: String, everywhere: Bool = false) async {
        if let session = sessions.removeValue(forKey: accountID) {
            _ = try? await session.client.postAuthLogout(body: .json(.init(allSessions: everywhere)))
            await session.stop()
        }
        try? environment.credentials.remove(accountID: accountID)
        accounts.removeAll { $0.id == accountID }
        if active?.id == accountID {
            active = nil
            if let next = accounts.first { await open(next) }
        }
    }

    /// Ends a session the server revoked (`session.revoked`, `subscription_required`).
    public func endRevokedSession(_ session: Session) async {
        await session.stop()
        sessions[session.id] = nil
        try? environment.credentials.remove(accountID: session.id)
        accounts.removeAll { $0.id == session.id }
        if active?.id == session.id { active = nil }
    }

    // MARK: - Gates after sign-in

    public func acceptTerms(_ session: Session) async throws {
        do {
            let me = try await session.client.postMeTerms(body: .json(.init(acceptedTermsVersion: session.me.termsVersion)))
                .ok.body.json
            session.replaceMe(me)
        } catch {
            throw ILError.from(error)
        }
    }

    public func claimHandle(_ handle: String, in session: Session) async throws {
        do {
            let me = try await session.client.putMeHandle(body: .json(.init(handle: handle))).ok.body.json
            session.replaceMe(me)
            if var account = accounts.first(where: { $0.id == session.id }) {
                account.handle = me.handle
                try? environment.credentials.save(account)
                accounts = (try? environment.credentials.loadAccounts()) ?? accounts
            }
        } catch {
            throw ILError.from(error)
        }
    }

    public func isHandleAvailable(_ handle: String, in session: Session) async -> Bool? {
        try? await session.client.getHandlesHandleAvailability(path: .init(handle: handle)).ok.body.json.available
    }
}
