import Foundation
import ILCore

/// Builds response bodies in the production shapes (checked by decoding with the generated types).
extension MockState {
    func iso(_ date: Date?) -> JSONValue { date.map { .string(ISO8601.string($0)) } ?? .null }

    func authorJSON(_ id: String) -> JSONValue {
        let user = users[id]
        return [
            "id": .string(id), "handle": .string(user?.handle ?? "unknown"),
            "display_name": .string(user?.displayName ?? "Unknown"), "avatar_url": nil, "inactive": false,
        ]
    }

    func meJSON(_ id: String) -> JSONValue {
        let user = users[id]!
        let messageCount = messages.filter { $0.authorID == id && $0.status == "published" }.count
        let resolved = appSettings(id)
        return [
            "id": .string(id), "handle": .string(user.handle), "display_name": .string(user.displayName),
            "avatar_url": nil, "header_url": nil, "bio": .optional(user.bio),
            "links": .array(user.links.map { ["url": .string($0)] }),
            "pronouns": .optional(user.pronouns), "location_label": .optional(user.location),
            "is_private": .bool(user.isPrivate), "noindex": false, "inactive": false, "redacted": false,
            "counts": ["followers": .number(Double(followers(of: id).count)),
                       "following": .number(Double(following(of: id).count)),
                       "messages": .number(Double(messageCount))],
            "pinned": [], "created_at": iso(Date(timeIntervalSince1970: 1_790_000_000)),
            "substratal_user_id": .string("usr_\(id.dropFirst(2))"),
            "email_verified": .bool(user.emailVerified), "access": "active", "plan": .string(user.plan),
            "standing": "active", "timezone": "America/Los_Angeles", "locale": "en", "theme": "system",
            "needs_handle": .bool(user.needsHandle), "handle_change_available_at": .optional(user.handleChangeAvailableAt),
            "terms_version": .string(termsVersion),
            "accepted_terms_version": user.needsTerms ? nil : .string(termsVersion),
            "needs_terms_acceptance": .bool(user.needsTerms),
            "claimed_legacy_account": false, "just_claimed": false,
            "mfa_enabled": .bool(user.mfaEnabled),
            "settings": [
                "is_private": .bool(user.isPrivate), "noindex": false,
                "dm_policy": resolved["dm_policy"] ?? "mutuals",
                "mention_policy": resolved["mention_policy"] ?? "anyone",
                "discoverable": resolved["discoverable"] ?? true,
            ],
        ]
    }

    func profileJSON(_ id: String, viewer: String) -> JSONValue {
        let user = users[id]!
        let redacted = user.isPrivate && viewer != id && !isFollowing(viewer, id)
        let followState: String = isFollowing(viewer, id) ? "accepted"
            : followRequests.contains("\(viewer)>\(id)") ? "pending" : "none"
        return [
            "id": .string(id), "handle": .string(user.handle), "display_name": .string(user.displayName),
            "avatar_url": nil, "header_url": nil, "bio": redacted ? nil : .optional(user.bio),
            "links": .array(redacted ? [] : user.links.map { ["url": .string($0)] }),
            "pronouns": .optional(user.pronouns), "location_label": .optional(user.location),
            "is_private": .bool(user.isPrivate), "noindex": false, "inactive": false, "redacted": .bool(redacted),
            "counts": ["followers": .number(Double(followers(of: id).count)),
                       "following": .number(Double(following(of: id).count)),
                       "messages": .number(Double(messages.filter { $0.authorID == id && $0.status == "published" }.count))],
            "pinned": [], "created_at": iso(Date(timeIntervalSince1970: 1_790_000_000)),
            "viewer": [
                "following": .string(followState), "followed_by": .bool(isFollowing(id, viewer)),
                "blocking": .bool(blocks.contains("\(viewer)>\(id)")), "muting": .bool(mutes.contains("\(viewer)>\(id)")),
            ],
        ]
    }

    func messageJSON(_ message: MockMessage, viewer: String, includeSubject: Bool = true) -> JSONValue {
        let replies = messages.filter { $0.parentID == message.id && $0.status == "published" }.count
        let quotes = messages.filter { $0.subjectID == message.id && $0.kind == "quote" }.count
        let author = users[message.authorID]
        var json: [String: JSONValue] = [
            "id": .string(message.id), "kind": .string(message.kind), "author": authorJSON(message.authorID),
            "visibility": .string(message.visibility), "org_id": .optional(message.orgID), "status": .string(message.status),
            "content": .string(message.status == "deleted" ? "" : message.content),
            "content_warning": .optional(message.contentWarning),
            "tags": .array(message.tags.map { ["tag": .string($0.lowercased()), "display": .string($0)] }),
            "mentions": [], "media": [], "link_cards": [],
            "parent_id": .optional(message.parentID), "root_id": .optional(message.rootID),
            "subject_id": .optional(message.subjectID),
            "counts": ["replies": .number(Double(replies)), "digs": .number(Double(message.diggers.count)),
                       "pushes": .number(Double(message.pushers.count)), "quotes": .number(Double(quotes))],
            "edited": .bool(!message.edits.isEmpty), "edit_count": .number(Double(message.edits.count)),
            "scheduled_at": iso(message.scheduledAt), "published_at": iso(message.publishedAt),
            "created_at": iso(message.createdAt),
            "route": .string("/@\(author?.handle ?? "unknown")/m/\(message.id)"),
            "viewer": ["dug": .bool(message.diggers.contains(viewer)), "pushed": .bool(message.pushers.contains(viewer)),
                       "bookmarked": .bool(message.bookmarkedBy.contains(viewer))],
            "syndication": [],
        ]
        if includeSubject, let subjectID = message.subjectID {
            if let subject = self.message(subjectID), subject.status != "deleted" {
                json["subject"] = messageJSON(subject, viewer: viewer, includeSubject: false)
            } else {
                json["subject"] = ["id": .string(subjectID), "deleted": true]
            }
        }
        return .object(json)
    }

    func notificationJSON(_ notification: MockNotification) -> JSONValue {
        let actor = users[notification.actorID]
        return [
            "id": .string(notification.id), "category": .string(notification.category),
            "title": .string(notification.title), "body": .optional(notification.body),
            "route": .string(notification.route), "state": .string(notification.state),
            "read_at": notification.state == "unread" ? nil : iso(notification.createdAt),
            "created_at": iso(notification.createdAt),
            "actors": [[
                "id": .string(notification.actorID), "handle": .string(actor?.handle ?? ""),
                "display_name": .string(actor?.displayName ?? ""), "avatar_url": nil,
            ]],
        ]
    }

    func page(_ items: [JSONValue], cursor: String?, limit: Int) -> JSONValue {
        let start = cursor.flatMap(Int.init) ?? 0
        let slice = Array(items.dropFirst(start).prefix(limit))
        let next = start + slice.count
        let hasMore = next < items.count
        return ["data": .array(slice), "page": ["next_cursor": hasMore ? .string(String(next)) : nil, "has_more": .bool(hasMore)]]
    }

    func followers(of id: String) -> [String] {
        follows.compactMap { pair in
            let parts = pair.split(separator: ">").map(String.init)
            return parts[1] == id ? parts[0] : nil
        }
    }

    func following(of id: String) -> [String] {
        follows.compactMap { pair in
            let parts = pair.split(separator: ">").map(String.init)
            return parts[0] == id ? parts[1] : nil
        }
    }
}
