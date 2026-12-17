import Foundation
import ILAPI

/// Builds a generated request payload from JSON (type-checked by the generated decoder).
func payload<T: Decodable>(_ json: JSONValue, as type: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(json))
}

/// Turns any generated response into JSON for small local view models.
func json(_ value: some Encodable) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
}

/// Step-up re-authentication (SPECIFICATION.md 3.2): two-factor code, recovery code or passkey.
public struct StepUpService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public func reauthenticate(code: String?, recoveryCode: String?) async throws {
        try await api {
            var body: [String: JSONValue] = [:]
            if let code { body["code"] = .string(code) }
            if let recoveryCode { body["recovery_code"] = .string(recoveryCode) }
            _ = try await client.postAuthReauthenticate(body: .json(try payload(.object(body)))).ok
        }
    }
}

/// Email, password, two-factor, sessions and deletion (SPECIFICATION.md 13.2).
public struct AccountService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public struct EmailState: Sendable, Equatable {
        public var email: String?
        public var pendingEmail: String?
        public var verified: Bool
        public var mfaEnabled: Bool?
    }

    public struct Device: Identifiable, Sendable, Hashable {
        public var id: String
        public var kind: String
        public var label: String?
        public var createdAt: Date?
        public var expiresAt: Date?
    }

    public struct TotpEnrollment: Sendable, Equatable {
        public var secret: String
        public var otpauthURI: String
    }

    public func email() async throws -> EmailState {
        try await api {
            let state = try await client.getMeEmail().ok.body.json
            return EmailState(email: state.email, pendingEmail: state.pendingEmail, verified: state.emailVerified, mfaEnabled: state.mfaEnabled)
        }
    }

    public func changeEmail(_ email: String) async throws -> EmailState {
        try await api {
            let state = try await client.postMeEmail(body: .json(try payload(["email": .string(email)]))).ok.body.json
            return EmailState(email: state.email, pendingEmail: state.pendingEmail, verified: state.emailVerified, mfaEnabled: state.mfaEnabled)
        }
    }

    public func resendVerification() async throws {
        try await api { _ = try await client.postAuthEmailVerifyResend(body: .json(try payload([:]))).noContent }
    }

    public func changePassword(current: String, new: String) async throws {
        try await api {
            _ = try await client.postMePassword(body: .json(try payload(["current_password": .string(current), "new_password": .string(new)]))).noContent
        }
    }

    public func startTotp() async throws -> TotpEnrollment {
        try await api {
            let value = try json(try await client.postMeMfaTotp(body: .json(try payload([:]))).ok.body.json)
            return TotpEnrollment(secret: value["secret"]?.stringValue ?? "", otpauthURI: value["otpauth_uri"]?.stringValue ?? "")
        }
    }

    /// Returns the 10 recovery codes (shown once) when TOTP is the first method.
    public func confirmTotp(code: String) async throws -> [String] {
        try await api {
            let value = try json(try await client.postMeMfaTotpConfirm(body: .json(try payload(["code": .string(code)]))).ok.body.json)
            return value["recovery_codes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        }
    }

    public func disableTotp(code: String?, recoveryCode: String?) async throws {
        try await api {
            var body: [String: JSONValue] = [:]
            if let code { body["code"] = .string(code) }
            if let recoveryCode { body["recovery_code"] = .string(recoveryCode) }
            _ = try await client.postMeMfaTotpDisable(body: .json(try payload(.object(body)))).noContent
        }
    }

    public func devices() async throws -> [Device] {
        try await api {
            let list = try await client.getMeSessions().ok.body.json
            return (list.ilDevices ?? []).map {
                Device(id: $0.id, kind: $0.clientKind, label: $0.deviceLabel,
                       createdAt: ISO8601.date($0.createdAt), expiresAt: ISO8601.date($0.expiresAt))
            }
        }
    }

    public func revokeSession(_ id: String) async throws {
        try await api { _ = try await client.deleteMeSessionsId(path: .init(id: id)).noContent }
    }

    public func revokeOtherSessions() async throws {
        try await api { _ = try await client.postMeSessionsRevokeAll(body: .json(try payload(["keep_current": true]))).ok }
    }

    /// Requests deletion (step-up). Returns when the account will be permanently deleted.
    public func requestDeletion(reason: String?) async throws -> Date? {
        try await api {
            let output = try await client.postMeDeletion(body: .json(try payload(reason.map { ["reason": .string($0)] } ?? [:])))
            let value: JSONValue
            switch output {
            case .ok(let ok): value = try json(try ok.body.json)
            case .accepted(let accepted): value = try json(try accepted.body.json)
            default: _ = try output.ok; value = .null
            }
            return ISO8601.date(value["scheduled_for"]?.stringValue)
        }
    }

    public func cancelDeletion() async throws {
        try await api { _ = try await client.deleteMeDeletion().noContent }
    }

    public func subscriptionPortalURL(returnURL: String) async throws -> URL? {
        try await api {
            URL(string: try await client.postMeSubscriptionPortal(body: .json(try payload(["return_url": .string(returnURL)]))).created.body.json.url)
        }
    }
}

/// Profile fields owned by InterlinedList (13.1). Display name and avatar live in SubstratalApps.
public struct ProfileService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public func update(bio: String?, pronouns: String?, location: String?, links: [String]) async throws -> Schemas.Me {
        try await api {
            let body: JSONValue = [
                "bio": .optional(bio?.isEmpty == true ? nil : bio),
                "pronouns": .optional(pronouns?.isEmpty == true ? nil : pronouns),
                "location_label": .optional(location?.isEmpty == true ? nil : location),
                "links": .array(links.filter { !$0.isEmpty }.prefix(4).map { ["url": .string($0)] }),
            ]
            return try await client.patchMeProfile(body: .json(try payload(body))).ok.body.json
        }
    }

    public func setHeader(mediaID: String?) async throws -> Schemas.Me {
        try await api { try await client.patchMeProfile(body: .json(try payload(["header_media_id": .optional(mediaID)]))).ok.body.json }
    }
}

/// Notification channels per category (13.5). `PUT` replaces the whole matrix.
public struct NotificationPreferencesService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public struct Channels: Sendable, Hashable {
        public var inApp: Bool
        public var push: Bool
        public var email: String  // immediate | digest | off
    }

    public func load() async throws -> [String: Channels] {
        try await api { Self.decode(try json(try await client.getMeNotificationPreferences().ok.body.json)) }
    }

    /// Always sends every category, so nothing silently resets to its default.
    public func save(_ matrix: [String: Channels]) async throws -> [String: Channels] {
        try await api {
            let body: JSONValue = ["matrix": .object(matrix.mapValues { ["in_app": .bool($0.inApp), "push": .bool($0.push), "email": .string($0.email)] })]
            return Self.decode(try json(try await client.putMeNotificationPreferences(body: .json(try payload(body))).ok.body.json))
        }
    }

    static func decode(_ value: JSONValue) -> [String: Channels] {
        (value["matrix"]?.objectValue ?? [:]).mapValues {
            Channels(inApp: $0["in_app"]?.boolValue ?? true, push: $0["push"]?.boolValue ?? false, email: $0["email"]?.stringValue ?? "off")
        }
    }
}

/// API tokens, webhooks and usage (13.8).
public struct DeveloperService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public struct Token: Identifiable, Sendable, Hashable {
        public var id: String, name: String, prefix: String, scopes: [String]
        public var expiresAt: Date?, lastUsedAt: Date?
    }

    public struct Webhook: Identifiable, Sendable, Hashable {
        public var id: String, url: String, events: [String], status: String, failureCount: Int
    }

    public static let scopes = ["profile:read", "profile:write", "messages:read", "messages:write", "lists:read", "lists:write",
                                "documents:read", "documents:write", "dm:read", "dm:write", "notifications:read", "social:read",
                                "social:write", "media:write", "exports:run", "webhooks:manage", "orgs:read"]
    public static let webhookEvents = ["message.created", "message.updated", "message.deleted", "mention.created", "follow.created",
                                       "list.row.created", "list.row.updated", "list.row.deleted", "list.updated", "document.updated",
                                       "document.published", "share.granted", "syndication.failed", "export.ready"]

    public func tokens() async throws -> [Token] {
        try await api {
            try await client.getMeTokens().ok.body.json.data.filter { $0.revokedAt == nil }.map {
                Token(id: $0.id, name: $0.name, prefix: $0.prefix, scopes: $0.scopes.map(\.rawValue),
                      expiresAt: ISO8601.date($0.expiresAt), lastUsedAt: ISO8601.date($0.lastUsedAt))
            }
        }
    }

    /// Creates a token (step-up). The secret `ilp_…` value is returned once.
    public func createToken(name: String, scopes: [String], days: Int) async throws -> String {
        try await api {
            let body: JSONValue = ["name": .string(name), "scopes": .array(scopes.map(JSONValue.string)), "expires_in_days": .number(Double(days))]
            return try await client.postMeTokens(body: .json(try payload(body))).created.body.json.token
        }
    }

    public func revokeToken(_ id: String) async throws {
        try await api { _ = try await client.deleteMeTokensId(path: .init(id: id)).noContent }
    }

    public func webhooks() async throws -> [Webhook] {
        try await api {
            try await client.getMeWebhooks().ok.body.json.data.map {
                Webhook(id: $0.id, url: $0.url, events: $0.events, status: $0.status, failureCount: $0.failureCount)
            }
        }
    }

    /// Adds a webhook (step-up). The signing secret is returned once.
    public func createWebhook(url: String, events: [String]) async throws -> String {
        try await api {
            let body: JSONValue = ["url": .string(url), "events": .array(events.map(JSONValue.string))]
            return try await client.postMeWebhooks(body: .json(try payload(body))).created.body.json.secret
        }
    }

    public func setWebhookPaused(_ id: String, _ paused: Bool) async throws {
        try await api { _ = try await client.patchMeWebhooksId(path: .init(id: id), body: .json(try payload(["status": paused ? "paused" : "active"]))).ok }
    }

    public func deleteWebhook(_ id: String) async throws {
        try await api { _ = try await client.deleteMeWebhooksId(path: .init(id: id)).noContent }
    }

    public func testWebhook(_ id: String) async throws {
        try await api { _ = try await client.postMeWebhooksIdTest(path: .init(id: id)).accepted }
    }

    public func rotateSecret(_ id: String) async throws -> String {
        try await api { try await client.postMeWebhooksIdRotateSecret(path: .init(id: id)).ok.body.json.secret }
    }
}

/// Exports and imports (13.9).
public struct DataService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public struct Job: Identifiable, Sendable, Hashable {
        public var id: String
        public var status: String
        public var createdAt: Date?
        public var downloadURL: URL?
    }

    public static let kinds = ["messages", "lists", "list_rows", "documents", "follows", "bookmarks", "blog"]

    public func startExport(kinds: [String], format: String, scope: String, idempotencyKey: String = UUID().uuidString) async throws -> String {
        try await api {
            let body: JSONValue = ["kinds": .array(kinds.map(JSONValue.string)), "format": .string(format), "scope": .string(scope)]
            return try await client.postExports(headers: .init(idempotencyKey: idempotencyKey), body: .json(try payload(body))).accepted.body.json.exportId
        }
    }

    public func exports() async throws -> [Job] {
        try await api { try await client.getExports().ok.body.json.data.map { try Self.job(json($0)) } }
    }

    /// Each read mints a fresh 24-hour download URL when the export is ready.
    public func export(_ id: String) async throws -> Job {
        try await api { try Self.job(json(try await client.getExportsId(path: .init(id: id)).ok.body.json)) }
    }

    public func startImport(kind: String, mediaID: String) async throws -> String {
        try await api {
            let body: JSONValue = ["kind": .string(kind), "media_id": .string(mediaID)]
            let started = try json(try await client.postImports(body: .json(try payload(body))).accepted.body.json)
            return started["import_id"]?.stringValue ?? started["id"]?.stringValue ?? ""
        }
    }

    public func importJob(_ id: String) async throws -> Job {
        try await api { try Self.job(json(try await client.getImportsId(path: .init(id: id)).ok.body.json)) }
    }

    static func job(_ value: JSONValue) -> Job {
        Job(id: value["id"]?.stringValue ?? "", status: value["status"]?.stringValue ?? "queued",
            createdAt: ISO8601.date(value["created_at"]?.stringValue),
            downloadURL: (value["download_url"]?.stringValue ?? value["url"]?.stringValue).flatMap(URL.init(string:)))
    }
}

/// The read-only Blog tab (SPECIFICATION.md 14).
public struct BlogService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    public struct Post: Identifiable, Sendable, Hashable {
        public var id: String, title: String, slug: String, authorHandle: String, authorName: String
        public var excerpt: String?, heroURL: String?, heroAlt: String?, tags: [String], publishedAt: Date?, route: String
    }

    static func post(_ value: JSONValue) -> Post {
        let blog = value["blog"]
        return Post(
            id: value["id"]?.stringValue ?? "", title: value["title"]?.stringValue ?? "",
            slug: blog?["slug"]?.stringValue ?? value["slug"]?.stringValue ?? "",
            authorHandle: value["author"]?["handle"]?.stringValue ?? "", authorName: value["author"]?["display_name"]?.stringValue ?? "",
            excerpt: blog?["excerpt"]?.stringValue, heroURL: blog?["hero_url"]?.stringValue, heroAlt: blog?["hero_alt"]?.stringValue,
            tags: blog?["tags"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            publishedAt: ISO8601.date(blog?["published_at"]?.stringValue), route: value["route"]?.stringValue ?? ""
        )
    }

    /// The official InterlinedList blog.
    public func official(tag: String? = nil) async throws -> [Post] {
        try await api { try await client.getBlog(query: .init(tag: tag)).ok.body.json.data.map { Self.post(try json($0)) } }
    }

    /// A member's blog (including your own). Items don't repeat the author, so it's filled in here.
    public func member(id userID: String, handle: String, displayName: String, tag: String? = nil) async throws -> [Post] {
        try await api {
            try await client.getUsersIdBlog(path: .init(id: userID), query: .init(tag: tag)).ok.body.json.data.map {
                var post = Self.post(try json($0))
                post.authorHandle = handle
                post.authorName = displayName
                return post
            }
        }
    }

    public func officialPost(_ slug: String) async throws -> (Post, String) {
        try await api {
            let value = try json(try await client.getBlogSlug(path: .init(slug: slug)).ok.body.json)
            return (Self.post(value), value["markdown"]?.stringValue ?? "")
        }
    }

    public func memberPost(handle: String, slug: String) async throws -> (Post, String) {
        try await api {
            let value = try json(try await client.getUsersHandleBlogSlug(path: .init(handle: handle, slug: slug)).ok.body.json)
            return (Self.post(value), value["markdown"]?.stringValue ?? "")
        }
    }

    public func subscribe(blog: String, email: String) async throws {
        try await api { _ = try await client.postBlogSubscribe(body: .json(try payload(["blog": .string(blog), "email": .string(email)]))).accepted }
    }
}

public extension Session {
    var stepUp: StepUpService { StepUpService(client: client) }
    var account: AccountService { AccountService(client: client) }
    var profileService: ProfileService { ProfileService(client: client) }
    var notificationPreferences: NotificationPreferencesService { NotificationPreferencesService(client: client) }
    var developer: DeveloperService { DeveloperService(client: client) }
    var data: DataService { DataService(client: client) }
    var blog: BlogService { BlogService(client: client) }
}
