import Foundation
import ILAPI

/// SubstratalApps Organizations (SPECIFICATION.md 10.5, D-24).
public struct OrgItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var description: String?
    public var memberCount: Int?
    public var myRole: String?
    public var myMembershipStatus: String?
    public var status: String
    enum CodingKeys: String, CodingKey {
        case id, name, description, status, memberCount = "member_count", myRole = "my_role", myMembershipStatus = "my_membership_status"
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(OrgItem.self, from: value) }

    public var isAdmin: Bool { myRole == "org_admin" }
    public var isInvitation: Bool { myMembershipStatus == "pending" }
}

public struct OrgMemberItem: Decodable, Identifiable, Hashable, Sendable {
    public var userID: String
    public var handle: String?
    public var displayName: String?
    public var email: String?
    public var role: String
    public var membershipStatus: String
    public var id: String { userID }
    enum CodingKeys: String, CodingKey {
        case handle, email, role, userID = "user_id", displayName = "display_name", membershipStatus = "membership_status"
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(OrgMemberItem.self, from: value) }
}

public struct OrgService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    /// My organizations and pending invitations.
    public func list() async throws -> [OrgItem] {
        try await api { try await client.getOrgs().ok.body.json.data.map(OrgItem.init) }
    }

    public func create(name: String) async throws -> OrgItem {
        try await api { try OrgItem(try await client.postOrgs(headers: .init(idempotencyKey: UUID().uuidString), body: .json(try payload(["name": .string(name)]))).created.body.json) }
    }

    public func update(_ id: String, name: String, description: String?) async throws -> OrgItem {
        try await api {
            try OrgItem(try await client.patchOrgsOrgId(path: .init(orgId: id),
                                                       body: .json(try payload(["name": .string(name), "description": .optional(description)]))).ok.body.json)
        }
    }

    public func accept(_ id: String) async throws -> OrgItem {
        try await api { try OrgItem(try await client.postOrgsOrgIdMembersMeAccept(path: .init(orgId: id)).ok.body.json) }
    }

    public func members(_ id: String) async throws -> [OrgMemberItem] {
        try await api { try await client.getOrgsOrgIdMembers(path: .init(orgId: id)).ok.body.json.data.map(OrgMemberItem.init) }
    }

    public func invite(_ id: String, email: String, role: String) async throws {
        try await api { _ = try await client.postOrgsOrgIdMembers(path: .init(orgId: id), body: .json(try payload(["email": .string(email), "role": .string(role)]))).created }
    }

    public func setRole(_ id: String, member: String, role: String) async throws {
        try await api { _ = try await client.patchOrgsOrgIdMembersUsr(path: .init(orgId: id, usr: member), body: .json(try payload(["role": .string(role)]))).ok }
    }

    /// Removes a member, or leaves / declines when `member` is me.
    public func remove(_ id: String, member: String) async throws {
        try await api { _ = try await client.deleteOrgsOrgIdMembersUsr(path: .init(orgId: id, usr: member)).noContent }
    }

    public func feed(_ id: String, cursor: String? = nil) async throws -> Page<MessageItem> {
        try await api { try MessageService.page(try await client.getOrgsOrgIdFeed(path: .init(orgId: id), query: .init(cursor: cursor)).ok.body.json) }
    }

    /// Titles and routes of the org's lists and documents (opened through the link router).
    public func items(_ id: String) async throws -> (lists: [(title: String, route: String)], documents: [(title: String, route: String)]) {
        try await api {
            let lists = try json(try await client.getOrgsOrgIdLists(path: .init(orgId: id)).ok.body.json)
            let documents = try json(try await client.getOrgsOrgIdDocuments(path: .init(orgId: id)).ok.body.json)
            func pairs(_ value: JSONValue) -> [(String, String)] {
                (value["data"]?.arrayValue ?? []).map { ($0["title"]?.stringValue ?? "Untitled", $0["route"]?.stringValue ?? "") }
            }
            return (pairs(lists), pairs(documents))
        }
    }

    public func subscriptionManageURL(_ id: String) async throws -> URL? {
        try await api { URL(string: try await client.getOrgsOrgIdSubscription(path: .init(orgId: id)).ok.body.json.manageUrl) }
    }
}

public extension Session {
    var orgs: OrgService { OrgService(client: client) }
}
