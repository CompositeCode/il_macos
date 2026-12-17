import Foundation
import Security

/// A device-token pair for one signed-in account (SPECIFICATION.md 3.2).
public struct TokenPair: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Refresh a day before the access token expires.
    public func needsRefresh(now: Date = .now) -> Bool {
        expiresAt.timeIntervalSince(now) < 24 * 60 * 60
    }
}

/// What the app remembers about each account on this Mac (up to 5).
public struct StoredAccount: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    public var avatarURL: URL?
    public var tokens: TokenPair

    public init(id: String, handle: String, displayName: String, avatarURL: URL?, tokens: TokenPair) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.tokens = tokens
    }
}

public protocol CredentialStore: Sendable {
    func loadAccounts() throws -> [StoredAccount]
    func save(_ account: StoredAccount) throws
    func remove(accountID: String) throws
}

public enum CredentialStoreError: Error, Equatable {
    case keychain(OSStatus)
}

/// Keeps every account (with its token pair) in the Keychain, one item per account.
public struct KeychainCredentialStore: CredentialStore {
    public let service: String

    public init(service: String = "com.interlinedlist.macos.auth") {
        self.service = service
    }

    public func loadAccounts() throws -> [StoredAccount] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [Data] else {
            throw CredentialStoreError.keychain(status)
        }
        let decoder = JSONDecoder()
        return items.compactMap { try? decoder.decode(StoredAccount.self, from: $0) }
            .sorted { $0.handle < $1.handle }
    }

    public func save(_ account: StoredAccount) throws {
        let data = try JSONEncoder().encode(account)
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.id,
        ]
        let update = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw CredentialStoreError.keychain(update) }
        var add = match
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
    }

    public func remove(accountID: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.keychain(status)
        }
    }
}

/// Used by tests and by the mock API mode, so UI tests never touch the Keychain.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var accounts: [String: StoredAccount] = [:]

    public init(_ accounts: [StoredAccount] = []) {
        for account in accounts { self.accounts[account.id] = account }
    }

    public func loadAccounts() throws -> [StoredAccount] {
        lock.withLock { accounts.values.sorted { $0.handle < $1.handle } }
    }

    public func save(_ account: StoredAccount) throws {
        lock.withLock { accounts[account.id] = account }
    }

    public func remove(accountID: String) throws {
        lock.withLock { _ = accounts.removeValue(forKey: accountID) }
    }
}
