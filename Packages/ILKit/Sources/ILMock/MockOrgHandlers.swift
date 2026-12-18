import Foundation
import ILCore

extension MockInterlinedList {
    /// Organization routes. Runs under `state.lock`.
    func handleOrgs(_ call: MockCall, me: String) -> MockReply? {
        let orgID = call.segment(after: "orgs")
        switch call.operationID {
        case "getOrgs":
            let mine = state.orgMembers.filter { $0.value[me] != nil }.keys.sorted()
            return .ok(["data": .array(mine.map { orgJSON($0, me: me) })])
        case "postOrgs":
            let id = state.ids.next("org")
            state.orgs[id] = (call.string("name") ?? "Organization", nil)
            state.orgMembers[id] = [me: "active"]
            state.orgRoles[id] = [me: "org_admin"]
            return .created(orgJSON(id, me: me)).with(event: "orgs.changed")
        case "getOrgsOrgId":
            guard let orgID, state.orgs[orgID] != nil else { return .error(404, "org_not_found", "That organization doesn't exist.") }
            return .ok(orgJSON(orgID, me: me))
        case "patchOrgsOrgId":
            guard let orgID, isAdmin(orgID, me) else { return .error(403, "forbidden", "Only admins can change this.") }
            state.orgs[orgID] = (call.string("name") ?? state.orgs[orgID]?.name ?? "", call.body?["description"]?.stringValue)
            return .ok(orgJSON(orgID, me: me))
        case "postOrgsOrgIdMembersMeAccept":
            guard let orgID, state.orgMembers[orgID]?[me] == "pending" else { return .notFound }
            state.orgMembers[orgID]?[me] = "active"
            return .ok(orgJSON(orgID, me: me)).with(event: "orgs.changed")
        case "getOrgsOrgIdMembers":
            guard let orgID, state.orgMembers[orgID]?[me] == "active" else { return .error(403, "not_org_member", "You're not a member.") }
            let members: [JSONValue] = (state.orgMembers[orgID] ?? [:]).keys.sorted().map { memberJSON(orgID, $0) }
            return .ok(["data": .array(members), "page": ["next_cursor": nil, "has_more": false]])
        case "postOrgsOrgIdMembers":
            guard let orgID, isAdmin(orgID, me) else { return .error(403, "forbidden", "Only admins can invite.") }
            let email = call.string("email") ?? ""
            let invitee = state.users.values.first { $0.email == email }?.id ?? state.addUser(handle: "", name: email, email: email)
            if state.orgMembers[orgID]?[invitee] != nil { return .error(409, "already_member", "They're already a member.") }
            state.orgMembers[orgID]?[invitee] = "pending"
            state.orgRoles[orgID]?[invitee] = call.string("role") ?? "member"
            return .created(memberJSON(orgID, invitee))
        case "patchOrgsOrgIdMembersUsr":
            guard let orgID, isAdmin(orgID, me), let user = call.segment(after: "members") else { return .error(403, "forbidden", "Only admins can change roles.") }
            let role = call.string("role") ?? "member"
            if role == "member", adminCount(orgID) == 1, state.orgRoles[orgID]?[user] == "org_admin" {
                return .error(409, "last_org_admin", "An organization always keeps at least one admin.")
            }
            state.orgRoles[orgID]?[user] = role
            return .ok(memberJSON(orgID, user))
        case "deleteOrgsOrgIdMembersUsr":
            guard let orgID, let user = call.segment(after: "members") else { return .notFound }
            guard user == me || isAdmin(orgID, me) else { return .error(403, "forbidden", "Only admins can remove members.") }
            if state.orgRoles[orgID]?[user] == "org_admin", adminCount(orgID) == 1, state.orgMembers[orgID]?[user] == "active" {
                return .error(409, "last_org_admin", "Make someone else an admin first.")
            }
            state.orgMembers[orgID]?[user] = nil
            state.orgRoles[orgID]?[user] = nil
            return .noContent.with(event: "orgs.changed")
        case "getOrgsOrgIdFeed":
            guard let orgID, state.orgMembers[orgID]?[me] == "active" else { return .error(403, "not_org_member", "You're not a member.") }
            return messagesPage(call, me: me) { $0.orgID == orgID && $0.status == "published" }
        case "getOrgsOrgIdLists", "getOrgsOrgIdDocuments":
            return .ok(["data": []])
        case "getOrgsOrgIdSubscription":
            return .ok(["manage_url": "https://hub.substratalapps.invalid/orgs", "covered_count": nil, "member_scope": nil, "plan": "free", "status": nil])
        default:
            return nil
        }
    }

    private func isAdmin(_ org: String, _ user: String) -> Bool { state.orgRoles[org]?[user] == "org_admin" && state.orgMembers[org]?[user] == "active" }

    private func adminCount(_ org: String) -> Int {
        (state.orgRoles[org] ?? [:]).filter { $0.value == "org_admin" && state.orgMembers[org]?[$0.key] == "active" }.count
    }

    private func orgJSON(_ id: String, me: String) -> JSONValue {
        let org = state.orgs[id]
        return ["id": .string(id), "name": .string(org?.name ?? ""), "description": .optional(org?.description),
                "member_count": .number(Double(state.orgMembers[id]?.filter { $0.value == "active" }.count ?? 0)),
                "my_role": .string(state.orgRoles[id]?[me] ?? "member"),
                "my_membership_status": .string(state.orgMembers[id]?[me] ?? "pending"), "status": "active"]
    }

    private func memberJSON(_ org: String, _ user: String) -> JSONValue {
        let person = state.users[user]
        let status = state.orgMembers[org]?[user] ?? "pending"
        return ["user_id": .string(user), "handle": .optional(person?.handle.isEmpty == false ? person?.handle : nil),
                "display_name": .optional(person?.displayName), "email": .optional(person?.email), "avatar_url": nil,
                "role": .string(state.orgRoles[org]?[user] ?? "member"), "membership_status": .string(status),
                "invited_at": state.iso(state.now), "joined_at": status == "active" ? state.iso(state.now) : nil]
    }
}
