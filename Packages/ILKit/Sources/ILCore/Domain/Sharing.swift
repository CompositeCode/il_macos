import Foundation
import ILAPI

/// Things that can be shared with the share sheet (SPECIFICATION.md 7.8; also Lists and folders, 8.8).
public enum ShareResourceKind: String, CaseIterable, Sendable {
    case documents, lists
    case docFolders = "doc-folders"
    case listFolders = "list-folders"

    /// Folders have no visibility of their own.
    public var hasVisibility: Bool { self == .documents || self == .lists }
    public var noun: String {
        switch self {
        case .documents: "document"
        case .lists: "list"
        case .docFolders, .listFolders: "folder"
        }
    }
}

public struct ShareGrantItem: Decodable, Identifiable, Hashable, Sendable {
    struct Principal: Decodable, Hashable, Sendable {
        var displayName: String
        var handle: String?
        enum CodingKeys: String, CodingKey { case handle, displayName = "display_name" }
    }

    public var id: String
    public var principalType: String
    public var principalID: String
    public var role: ShareRole
    public var displayName: String
    public var handle: String?
    public var inheritedFrom: String?
    public var expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, role, principal
        case principalType = "principal_type", principalID = "principal_id", inheritedFrom = "inherited_from", expiresAt = "expires_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        principalType = try c.decodeIfPresent(String.self, forKey: .principalType) ?? "user"
        principalID = try c.decodeIfPresent(String.self, forKey: .principalID) ?? ""
        role = ShareRole(rawValue: try c.decodeIfPresent(String.self, forKey: .role) ?? "") ?? .viewer
        let principal = try c.decodeIfPresent(Principal.self, forKey: .principal)
        handle = principal?.handle
        displayName = principal?.displayName ?? principal?.handle ?? principalID
        inheritedFrom = try c.decodeIfPresent(String.self, forKey: .inheritedFrom)
        expiresAt = c.flexibleDate(.expiresAt)
    }

    public var isOrg: Bool { principalType == "org" }
    /// "All members of {org}" for organization grants.
    public var title: String { isOrg ? "All members of \(displayName)" : displayName }
}

public struct ShareInviteItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var email: String
    public var role: ShareRole
    public var expiresAt: Date?
    enum CodingKeys: String, CodingKey { case id, email, role, expiresAt = "expires_at" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        role = ShareRole(rawValue: try c.decodeIfPresent(String.self, forKey: .role) ?? "") ?? .viewer
        expiresAt = c.flexibleDate(.expiresAt)
    }
}

public struct ShareLinkItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var role: ShareRole
    public var hasPassword: Bool
    public var expiresAt: Date?
    public var lastUsedAt: Date?
    public var revokedAt: Date?
    /// Only in the create response: shown once.
    public var token: String?
    public var url: String?

    enum CodingKeys: String, CodingKey {
        case id, role, token, url
        case hasPassword = "has_password", expiresAt = "expires_at", lastUsedAt = "last_used_at", revokedAt = "revoked_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = ShareRole(rawValue: try c.decodeIfPresent(String.self, forKey: .role) ?? "") ?? .viewer
        hasPassword = try c.decodeIfPresent(Bool.self, forKey: .hasPassword) ?? false
        expiresAt = c.flexibleDate(.expiresAt)
        lastUsedAt = c.flexibleDate(.lastUsedAt)
        revokedAt = c.flexibleDate(.revokedAt)
        token = try c.decodeIfPresent(String.self, forKey: .token)
        url = try c.decodeIfPresent(String.self, forKey: .url)
    }

    /// The address to copy: the server's `url`, or `interlinedlist.com/s/<token>`.
    public var shareURL: String? { url ?? token.map { "https://interlinedlist.com/s/\($0)" } }
}

/// Who can see a resource (`GET …/access`).
public struct ShareAccess: Sendable, Hashable {
    public var visibility: String
    public var myRole: ShareRole
    public var ownerID: String
    public var grants: [ShareGrantItem]
    public var invites: [ShareInviteItem]
    /// Active links (revoked ones are left out).
    public var links: [ShareLinkItem]

    public var canManage: Bool { myRole >= .manager }
    public var assignableRoles: [ShareRole] { ShareRole.assignable(by: myRole) }
}

/// Link expiry choices (7.8).
public enum LinkExpiry: String, CaseIterable, Sendable, Identifiable {
    case never, oneDay = "1d", sevenDays = "7d", thirtyDays = "30d"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .never: "Never"
        case .oneDay: "1 day"
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        }
    }
}

/// A share link opened in the app (`GET /v1/shared/{token}`).
public struct SharedLinkTarget: Sendable, Hashable {
    public var resourceType: String
    public var resourceID: String
    public var role: String
    public var title: String
    public var route: String
}

/// Grants, invites, links, visibility and watching for documents, lists and their folders (7.8).
public struct SharingService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    static func access(_ value: JSONValue) throws -> ShareAccess {
        ShareAccess(
            visibility: value["visibility"]?.stringValue ?? "private",
            myRole: ShareRole(rawValue: value["my_role"]?.stringValue ?? "") ?? .none,
            ownerID: value["owner_id"]?.stringValue ?? "",
            grants: try (value["grants"]?.arrayValue ?? []).map { try Remap.decode(ShareGrantItem.self, from: $0) },
            invites: try (value["invites"]?.arrayValue ?? []).map { try Remap.decode(ShareInviteItem.self, from: $0) },
            links: try (value["links"]?.arrayValue ?? []).map { try Remap.decode(ShareLinkItem.self, from: $0) }.filter { $0.revokedAt == nil }
        )
    }

    public func access(_ kind: ShareResourceKind, _ id: String) async throws -> ShareAccess {
        try await api {
            let value: JSONValue
            switch kind {
            case .documents: value = try json(try await client.getDocumentsIdAccess(path: .init(id: id)).ok.body.json)
            case .lists: value = try json(try await client.getListsIdAccess(path: .init(id: id)).ok.body.json)
            case .docFolders: value = try json(try await client.getDocFoldersIdAccess(path: .init(id: id)).ok.body.json)
            case .listFolders: value = try json(try await client.getListFoldersIdAccess(path: .init(id: id)).ok.body.json)
            }
            return try Self.access(value)
        }
    }

    // MARK: People

    /// Shares with a person by handle.
    public func grant(_ kind: ShareResourceKind, _ id: String, handle: String, role: ShareRole, notifyByEmail: Bool = false) async throws -> ShareGrantItem {
        let clean = handle.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        return try await addGrant(kind, id, body: ["principal_type": "user", "handle": .string(clean), "role": .string(role.rawValue),
                                                   "notify_email": .bool(notifyByEmail)])
    }

    /// Shares with every member of an organization ("All members of {org}").
    public func grant(_ kind: ShareResourceKind, _ id: String, orgID: String, role: ShareRole) async throws -> ShareGrantItem {
        try await addGrant(kind, id, body: ["principal_type": "org", "principal_id": .string(orgID), "role": .string(role.rawValue)])
    }

    private func addGrant(_ kind: ShareResourceKind, _ id: String, body: JSONValue) async throws -> ShareGrantItem {
        try await api {
            let value: JSONValue
            switch kind {
            case .documents: value = try json(try await client.postDocumentsIdGrants(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            case .lists: value = try json(try await client.postListsIdGrants(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            case .docFolders: value = try json(try await client.postDocFoldersIdGrants(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            case .listFolders: value = try json(try await client.postListFoldersIdGrants(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            }
            return try Remap.decode(ShareGrantItem.self, from: value)
        }
    }

    public func changeRole(_ kind: ShareResourceKind, _ id: String, grantID: String, role: ShareRole) async throws -> ShareGrantItem {
        try await api {
            let body: JSONValue = ["role": .string(role.rawValue)]
            let value: JSONValue
            switch kind {
            case .documents:
                value = try json(try await client.patchDocumentsIdGrantsGrantId(path: .init(id: id, grantId: grantID), body: .json(try payload(body))).ok.body.json)
            case .lists:
                value = try json(try await client.patchListsIdGrantsGrantId(path: .init(id: id, grantId: grantID), body: .json(try payload(body))).ok.body.json)
            case .docFolders:
                value = try json(try await client.patchDocFoldersIdGrantsGrantId(path: .init(id: id, grantId: grantID), body: .json(try payload(body))).ok.body.json)
            case .listFolders:
                value = try json(try await client.patchListFoldersIdGrantsGrantId(path: .init(id: id, grantId: grantID), body: .json(try payload(body))).ok.body.json)
            }
            return try Remap.decode(ShareGrantItem.self, from: value)
        }
    }

    public func revoke(_ kind: ShareResourceKind, _ id: String, grantID: String) async throws {
        try await api {
            switch kind {
            case .documents: _ = try await client.deleteDocumentsIdGrantsGrantId(path: .init(id: id, grantId: grantID)).noContent
            case .lists: _ = try await client.deleteListsIdGrantsGrantId(path: .init(id: id, grantId: grantID)).noContent
            case .docFolders: _ = try await client.deleteDocFoldersIdGrantsGrantId(path: .init(id: id, grantId: grantID)).noContent
            case .listFolders: _ = try await client.deleteListFoldersIdGrantsGrantId(path: .init(id: id, grantId: grantID)).noContent
            }
        }
    }

    /// Leaves something shared with me by revoking my own grant.
    public func leave(_ kind: ShareResourceKind, _ id: String, userID: String) async throws {
        let access = try await access(kind, id)
        guard let mine = access.grants.first(where: { $0.principalType == "user" && $0.principalID == userID && $0.inheritedFrom == nil }) else {
            throw ILError(kind: .api(status: 404, code: "not_found"), message: "This wasn't shared with you directly.")
        }
        try await revoke(kind, id, grantID: mine.id)
    }

    // MARK: Email invites

    public func invite(_ kind: ShareResourceKind, _ id: String, email: String, role: ShareRole) async throws -> ShareInviteItem {
        try await api {
            let body: JSONValue = ["email": .string(email.trimmingCharacters(in: .whitespaces)), "role": .string(role.rawValue)]
            let value: JSONValue
            switch kind {
            case .documents: value = try json(try await client.postDocumentsIdInvites(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            case .lists: value = try json(try await client.postListsIdInvites(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            case .docFolders: value = try json(try await client.postDocFoldersIdInvites(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            case .listFolders: value = try json(try await client.postListFoldersIdInvites(path: .init(id: id), body: .json(try payload(body))).created.body.json)
            }
            return try Remap.decode(ShareInviteItem.self, from: value)
        }
    }

    public func revokeInvite(_ kind: ShareResourceKind, _ id: String, inviteID: String) async throws {
        try await api {
            switch kind {
            case .documents: _ = try await client.deleteDocumentsIdInvitesInviteId(path: .init(id: id, inviteId: inviteID)).noContent
            case .lists: _ = try await client.deleteListsIdInvitesInviteId(path: .init(id: id, inviteId: inviteID)).noContent
            case .docFolders: _ = try await client.deleteDocFoldersIdInvitesInviteId(path: .init(id: id, inviteId: inviteID)).noContent
            case .listFolders: _ = try await client.deleteListFoldersIdInvitesInviteId(path: .init(id: id, inviteId: inviteID)).noContent
            }
        }
    }

    // MARK: Links

    /// Creates a viewer, commenter or editor link. The returned `token` is shown once.
    public func createLink(_ kind: ShareResourceKind, _ id: String, role: ShareRole, expiry: LinkExpiry = .never,
                           password: String? = nil) async throws -> ShareLinkItem {
        guard [.viewer, .commenter, .editor].contains(role) else {
            throw ILError(kind: .api(status: 422, code: "validation_failed"), message: "Links can be viewer, commenter or editor links.")
        }
        var body: [String: JSONValue] = ["role": .string(role.rawValue)]
        if let password, !password.isEmpty { body["password"] = .string(password) }
        let bodyJSON = JSONValue.object(body)
        // `expires_at` is an `anyOf` the generated client leaves out, so it is patched in.
        return try await api {
            try await withBodyPatch(["expires_at": .string(expiry.rawValue)]) {
                let value: JSONValue
                switch kind {
                case .documents: value = try json(try await client.postDocumentsIdLinks(path: .init(id: id), body: .json(try payload(bodyJSON))).created.body.json)
                case .lists: value = try json(try await client.postListsIdLinks(path: .init(id: id), body: .json(try payload(bodyJSON))).created.body.json)
                case .docFolders: value = try json(try await client.postDocFoldersIdLinks(path: .init(id: id), body: .json(try payload(bodyJSON))).created.body.json)
                case .listFolders: value = try json(try await client.postListFoldersIdLinks(path: .init(id: id), body: .json(try payload(bodyJSON))).created.body.json)
                }
                return try Remap.decode(ShareLinkItem.self, from: value)
            }
        }
    }

    public func revokeLink(_ kind: ShareResourceKind, _ id: String, linkID: String) async throws {
        try await api {
            switch kind {
            case .documents: _ = try await client.deleteDocumentsIdLinksLinkId(path: .init(id: id, linkId: linkID)).noContent
            case .lists: _ = try await client.deleteListsIdLinksLinkId(path: .init(id: id, linkId: linkID)).noContent
            case .docFolders: _ = try await client.deleteDocFoldersIdLinksLinkId(path: .init(id: id, linkId: linkID)).noContent
            case .listFolders: _ = try await client.deleteListFoldersIdLinksLinkId(path: .init(id: id, linkId: linkID)).noContent
            }
        }
    }

    // MARK: Visibility and watching

    /// Changes visibility (manager+). `org` needs the organization.
    public func setVisibility(_ kind: ShareResourceKind, _ id: String, visibility: String, orgID: String? = nil) async throws {
        try await api {
            var body: [String: JSONValue] = ["visibility": .string(visibility)]
            if visibility == "org", let orgID { body["org_id"] = .string(orgID) }
            switch kind {
            case .documents: _ = try await client.patchDocumentsId(path: .init(id: id), body: .json(try payload(.object(body)))).ok
            case .lists: _ = try await client.patchListsId(path: .init(id: id), body: .json(try payload(.object(body)))).ok
            case .docFolders, .listFolders:
                throw ILError(kind: .api(status: 422, code: "validation_failed"), message: "Folders don't have their own visibility.")
            }
        }
    }

    public func watch(_ kind: ShareResourceKind, _ id: String, immediate: Bool = false) async throws {
        try await api {
            let body: JSONValue = ["mode": immediate ? "immediate" : "digest"]
            switch kind {
            case .documents: _ = try await client.putDocumentsIdWatch(path: .init(id: id), body: .json(try payload(body))).ok
            case .lists: _ = try await client.putListsIdWatch(path: .init(id: id), body: .json(try payload(body))).ok
            case .docFolders: _ = try await client.putDocFoldersIdWatch(path: .init(id: id), body: .json(try payload(body))).ok
            case .listFolders: _ = try await client.putListFoldersIdWatch(path: .init(id: id), body: .json(try payload(body))).ok
            }
        }
    }

    public func unwatch(_ kind: ShareResourceKind, _ id: String) async throws {
        try await api {
            switch kind {
            case .documents: _ = try await client.deleteDocumentsIdWatch(path: .init(id: id)).noContent
            case .lists: _ = try await client.deleteListsIdWatch(path: .init(id: id)).noContent
            case .docFolders: _ = try await client.deleteDocFoldersIdWatch(path: .init(id: id)).noContent
            case .listFolders: _ = try await client.deleteListFoldersIdWatch(path: .init(id: id)).noContent
            }
        }
    }

    // MARK: Opening links and invites

    public func resolveLink(token: String, password: String? = nil) async throws -> SharedLinkTarget {
        try await api {
            let value = try await client.getSharedToken(path: .init(token: token), headers: .init(xSharePassword: password)).ok.body.json
            return SharedLinkTarget(resourceType: value.resourceType.rawValue, resourceID: value.resourceId,
                                    role: value.role.rawValue, title: value.title, route: value.route)
        }
    }

    /// **Add to my account**: turns a link into a grant.
    public func claimLink(token: String, password: String? = nil) async throws -> String {
        try await api {
            try await client.postSharedTokenClaim(path: .init(token: token), headers: .init(xSharePassword: password)).ok.body.json.resourceId
        }
    }

    public func acceptInvite(token: String) async throws -> String {
        try await api { try await client.postInvitesTokenAccept(path: .init(token: token)).ok.body.json.route }
    }
}

public extension Session {
    var sharing: SharingService { SharingService(client: client) }
}
