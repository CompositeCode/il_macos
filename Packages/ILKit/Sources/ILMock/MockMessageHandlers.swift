import Foundation
import ILCore

extension MockInterlinedList {
    // MARK: - Timeline

    func timeline(_ call: MockCall, me: String) -> MockReply {
        let tab = call.query["tab"] ?? "following"
        let showReplies = state.appSettings(me)["show_replies_in_timeline"]?.boolValue ?? false
        let followedTags = state.tagFollows[me] ?? []
        let items = state.messages.filter { message in
            guard message.status == "published", state.canSee(message, viewer: me) else { return false }
            guard !state.mutes.contains("\(me)>\(message.authorID)") else { return false }
            if message.kind == "reply" && !showReplies { return false }
            switch tab {
            case "mine": return message.authorID == me
            case "everything": return message.visibility == "public"
            case "followers": return state.isFollowing(message.authorID, me)
            default:
                return message.authorID == me || state.isFollowing(me, message.authorID)
                    || !followedTags.isDisjoint(with: message.tags.map { $0.lowercased() })
                    || message.orgID != nil
            }
        }
        return .ok(state.page(sortedJSON(items, me: me), cursor: call.query["cursor"], limit: call.int("limit") ?? 30))
    }

    func timelineUpdates(_ call: MockCall, me: String) -> MockReply {
        let since = call.query["since"] ?? ""
        let newer = state.messages.filter { $0.status == "published" && $0.id > since && state.canSee($0, viewer: me) }
        return .ok(["count": .number(Double(newer.count)), "newest_id": .optional(newer.map(\.id).max())])
    }

    func sortedJSON(_ messages: [MockMessage], me: String) -> [JSONValue] {
        messages.sorted { ($0.publishedAt ?? $0.createdAt) > ($1.publishedAt ?? $1.createdAt) }
            .map { state.messageJSON($0, viewer: me) }
    }

    func messagesPage(_ call: MockCall, me: String, where predicate: (MockMessage) -> Bool) -> MockReply {
        .ok(state.page(sortedJSON(state.messages.filter(predicate), me: me), cursor: call.query["cursor"], limit: call.int("limit") ?? 30))
    }

    // MARK: - Compose and edit

    func compose(_ call: MockCall, me: String) -> MockReply {
        guard state.users[me]?.emailVerified == true else {
            return .error(403, "email_unverified", "Verify your email address before posting.")
        }
        let content = call.string("content") ?? ""
        let limit = state.appSettings(me)["message_soft_limit"]?.intValue ?? 666
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error(422, "validation_failed", "Write something first.")
        }
        guard content.count <= max(limit, 100) else {
            return .error(422, "validation_failed", "That's longer than your \(limit)-character limit.")
        }
        let kind = call.string("kind") ?? "post"
        let id = state.ids.next("m")
        let at = state.tick()
        var message = MockMessage(id: id, authorID: me, kind: kind, visibility: call.string("visibility") ?? "public",
                                  content: content, contentWarning: call.string("content_warning"),
                                  tags: Self.hashtags(content) + (call.body?["tags"]?.arrayValue?.compactMap(\.stringValue) ?? []),
                                  createdAt: at, publishedAt: at)
        if kind == "reply", let parent = call.string("parent_id") {
            guard let parentMessage = state.message(parent) else { return .notFound }
            message.parentID = parent
            message.rootID = parentMessage.rootID ?? parent
            if parentMessage.authorID != me {
                state.notify(parentMessage.authorID, category: "message.reply", actor: me,
                             title: "\(state.users[me]?.displayName ?? "") replied to you", body: content,
                             route: "/@\(state.users[parentMessage.authorID]?.handle ?? "")/m/\(parent)")
            }
        }
        if kind == "quote" { message.subjectID = call.string("subject_id") }
        if message.visibility == "org" {
            guard let org = call.string("org_id") else { return .error(422, "org_id_required", "Choose an organization.") }
            guard state.orgMembers[org]?[me] == "active" else { return .error(403, "not_org_member", "You're not a member of that organization.") }
            message.orgID = org
        }
        if let scheduled = ISO8601.date(call.string("scheduled_at")) {
            message.status = "scheduled"
            message.scheduledAt = scheduled
            message.publishedAt = nil
        }
        if let draft = call.string("draft_id") { state.messages.removeAll { $0.id == draft } }
        state.messages.append(message)
        return .created(state.messageJSON(message, viewer: me)).with(event: "timeline.new", on: "feed", data: ["id": .string(id)])
    }

    static func hashtags(_ content: String) -> [String] {
        content.split(whereSeparator: { $0.isWhitespace }).compactMap { word in
            guard word.hasPrefix("#"), word.count > 1 else { return nil }
            return String(word.dropFirst()).trimmingCharacters(in: .punctuationCharacters)
        }
    }

    func getMessage(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "messages"), let message = state.message(id), state.canSee(message, viewer: me) else {
            return .notFound
        }
        return .ok(state.messageJSON(message, viewer: me))
    }

    func editMessage(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "messages"), let index = state.index(of: id) else { return .notFound }
        guard state.messages[index].authorID == me else { return .error(403, "forbidden", "Only the author can edit this.") }
        let order = ["public": 0, "followers": 1, "private": 2]
        if let visibility = call.string("visibility") {
            guard (order[visibility] ?? 0) >= (order[state.messages[index].visibility] ?? 0) else {
                return .error(422, "visibility_widening", "Visibility can only be narrowed after posting.")
            }
            state.messages[index].visibility = visibility
        }
        if let content = call.string("content"), content != state.messages[index].content {
            state.messages[index].edits.insert((state.messages[index].content, state.tick()), at: 0)
            state.messages[index].content = content
            state.messages[index].tags = Self.hashtags(content)
        }
        if let warning = call.body?["content_warning"] { state.messages[index].contentWarning = warning.stringValue }
        return .ok(state.messageJSON(state.messages[index], viewer: me)).with(event: "message.updated", on: "msg", data: ["id": .string(id)])
    }

    func deleteMessage(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "messages"), let index = state.index(of: id) else { return .notFound }
        guard state.messages[index].authorID == me else { return .error(403, "forbidden", "Only the author can delete this.") }
        state.messages[index].status = "deleted"
        return .noContent
    }

    func edits(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "messages"), let message = state.message(id) else { return .notFound }
        return .ok([
            "current": ["content": .string(message.content), "edited_at": message.edits.isEmpty ? nil : state.iso(message.edits.first?.at)],
            "data": .array(message.edits.enumerated().map { offset, edit in
                ["id": .string("\(id)_e\(offset)"), "content": .string(edit.content), "content_warning": nil, "edited_at": state.iso(edit.at)]
            }),
        ])
    }

    func thread(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "messages"), let message = state.message(id), state.canSee(message, viewer: me) else {
            return .notFound
        }
        var ancestors: [JSONValue] = []
        var cursor = message.parentID
        while let parentID = cursor, let parent = state.message(parentID) {
            ancestors.insert(state.messageJSON(parent, viewer: me, includeSubject: false), at: 0)
            cursor = parent.parentID
        }
        func replies(of parent: String, depth: Int) -> [JSONValue] {
            state.messages.filter { $0.parentID == parent && $0.status != "draft" && state.canSee($0, viewer: me) }
                .sorted { $0.createdAt < $1.createdAt }
                .map { reply in
                    let children = depth < 6 ? replies(of: reply.id, depth: depth + 1) : []
                    let more = depth >= 6 && state.messages.contains { $0.parentID == reply.id }
                    guard case .object(var json) = state.messageJSON(reply, viewer: me, includeSubject: false) else { return nil }
                    json["depth"] = .number(Double(depth))
                    json["replies"] = .array(children)
                    json["has_more_replies"] = .bool(more)
                    return .object(json)
                }
        }
        return .ok([
            "ancestors": .array(ancestors),
            "message": state.messageJSON(message, viewer: me, includeSubject: false),
            "replies": .array(replies(of: id, depth: 1)),
        ])
    }

    // MARK: - Reactions

    func dig(_ call: MockCall, me: String, on: Bool) -> MockReply {
        guard let id = call.segment(after: "messages"), let index = state.index(of: id) else { return .notFound }
        if on { state.messages[index].diggers.insert(me) } else { state.messages[index].diggers.remove(me) }
        return .ok(["dug": .bool(on), "digs": .number(Double(state.messages[index].diggers.count))])
    }

    func push(_ call: MockCall, me: String, on: Bool) -> MockReply {
        guard let id = call.segment(after: "messages"), let index = state.index(of: id) else { return .notFound }
        guard state.messages[index].visibility == "public" else {
            return .error(422, "not_pushable", "Only public messages can be pushed.")
        }
        if on {
            state.messages[index].pushers.insert(me)
            return .ok(state.messageJSON(state.messages[index], viewer: me))
        }
        state.messages[index].pushers.remove(me)
        return .noContent
    }

    func bookmark(_ call: MockCall, me: String, on: Bool) -> MockReply {
        guard let id = call.segment(after: "bookmarks"), let index = state.index(of: id) else { return .notFound }
        if on { state.messages[index].bookmarkedBy.insert(me) } else { state.messages[index].bookmarkedBy.remove(me) }
        return .noContent
    }

    func bookmarks(_ call: MockCall, me: String) -> MockReply {
        messagesPage(call, me: me) { $0.bookmarkedBy.contains(me) && $0.status == "published" }
    }

    func report(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "messages"), let index = state.index(of: id) else { return .notFound }
        state.messages[index].reports[me] = call.string("reason") ?? "other"
        return .created(["report_id": .string("rp_\(id.dropFirst(2))"), "status": "open"])
    }

    // MARK: - Drafts

    func saveDraft(_ call: MockCall, me: String) -> MockReply {
        let id = state.ids.next("m")
        let message = MockMessage(id: id, authorID: me, status: "draft", content: call.string("content") ?? "",
                                  contentWarning: call.string("content_warning"), createdAt: state.tick())
        state.messages.append(message)
        return .created(state.messageJSON(message, viewer: me))
    }

    func updateDraft(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "drafts"), let index = state.index(of: id), state.messages[index].authorID == me else {
            return .notFound
        }
        if let content = call.string("content") { state.messages[index].content = content }
        return .ok(state.messageJSON(state.messages[index], viewer: me))
    }

    func deleteDraft(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "drafts") else { return .notFound }
        state.messages.removeAll { $0.id == id && $0.authorID == me && $0.status == "draft" }
        return .noContent
    }

    func publishDraft(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "drafts"), let index = state.index(of: id), state.messages[index].authorID == me else {
            return .notFound
        }
        if let scheduled = ISO8601.date(call.string("scheduled_at")) {
            state.messages[index].status = "scheduled"
            state.messages[index].scheduledAt = scheduled
        } else {
            state.messages[index].status = "published"
            state.messages[index].publishedAt = state.tick()
        }
        return .ok(state.messageJSON(state.messages[index], viewer: me))
    }

    // MARK: - People

    func profile(_ call: MockCall, me: String) -> MockReply {
        guard let key = call.segment(after: "users"), let user = state.user(handleOrID: key) else { return .notFound }
        return .ok(state.profileJSON(user.id, viewer: me))
    }

    func userMessages(_ call: MockCall, me: String) -> MockReply {
        guard let key = call.segment(after: "users"), let user = state.user(handleOrID: key) else { return .notFound }
        if user.isPrivate && user.id != me && !state.isFollowing(me, user.id) {
            return .ok(state.page([], cursor: nil, limit: 30))
        }
        let kind = call.query["kind"] ?? "posts"
        return messagesPage(call, me: me) { message in
            guard message.status == "published", state.canSee(message, viewer: me) else { return false }
            switch kind {
            case "replies": return message.authorID == user.id && message.kind == "reply"
            case "dug": return message.diggers.contains(user.id)
            case "media": return false
            default: return message.authorID == user.id && message.kind != "reply"
            }
        }
    }

    func follow(_ call: MockCall, me: String) -> MockReply {
        guard let key = call.segment(after: "users"), let user = state.user(handleOrID: key) else { return .notFound }
        if user.isPrivate {
            state.followRequests.insert("\(me)>\(user.id)")
            return .ok(["status": "pending"])
        }
        state.follows.insert("\(me)>\(user.id)")
        return .ok(["status": "accepted"])
    }

    func unfollow(_ call: MockCall, me: String) -> MockReply {
        guard let key = call.segment(after: "users"), let user = state.user(handleOrID: key) else { return .notFound }
        state.follows.remove("\(me)>\(user.id)")
        state.followRequests.remove("\(me)>\(user.id)")
        return .noContent
    }

    func suggestions(me: String) -> MockReply {
        let people = state.users.values
            .filter { $0.id != me && !$0.handle.isEmpty && !state.isFollowing(me, $0.id) }
            .sorted { $0.handle < $1.handle }
            .map { state.profileJSON($0.id, viewer: me) }
        return .ok(["data": .array(people)])
    }

    func people(_ call: MockCall, me: String, _ list: (String) -> [String]) -> MockReply {
        guard let key = call.segment(after: "users"), let user = state.user(handleOrID: key) else { return .notFound }
        let profiles = list(user.id).sorted().map { state.profileJSON($0, viewer: me) }
        return .ok(state.page(profiles, cursor: call.query["cursor"], limit: call.int("limit") ?? 30))
    }

    func safety(_ call: MockCall, me: String, set keyPath: ReferenceWritableKeyPath<MockState, Set<String>>, on: Bool) -> MockReply {
        let key = call.segment(after: "blocks") ?? call.segment(after: "mutes") ?? ""
        guard let user = state.user(handleOrID: key) else { return .notFound }
        if on {
            state[keyPath: keyPath].insert("\(me)>\(user.id)")
            if keyPath == \MockState.blocks {
                state.follows.remove("\(me)>\(user.id)")
                state.follows.remove("\(user.id)>\(me)")
            }
        } else {
            state[keyPath: keyPath].remove("\(me)>\(user.id)")
        }
        return .noContent
    }

    func followRequests(_ call: MockCall, me: String) -> MockReply {
        let incoming = (call.query["direction"] ?? "incoming") == "incoming"
        let ids = state.followRequests.compactMap { pair -> String? in
            let parts = pair.split(separator: ">").map(String.init)
            return incoming ? (parts[1] == me ? parts[0] : nil) : (parts[0] == me ? parts[1] : nil)
        }
        return .ok(state.page(ids.sorted().map { state.profileJSON($0, viewer: me) }, cursor: nil, limit: 100))
    }

    func answerFollowRequest(_ call: MockCall, me: String, approve: Bool) -> MockReply {
        guard let user = call.segment(after: "follow-requests"), state.followRequests.remove("\(user)>\(me)") != nil else { return .notFound }
        if approve {
            state.follows.insert("\(user)>\(me)")
            return .ok(["status": "accepted"])
        }
        return .noContent
    }

    // MARK: - Notifications

    func notifications(_ call: MockCall, me: String) -> MockReply {
        let filter = call.query["state"]
        let items = state.notifications
            .filter { $0.recipientID == me && $0.state != "archived" && (filter == nil || $0.state == filter) }
            .sorted { $0.createdAt > $1.createdAt }
            .map { state.notificationJSON($0) }
        return .ok(state.page(items, cursor: call.query["cursor"], limit: call.int("limit") ?? 30))
    }

    func patchNotification(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "notifications"),
              let index = state.notifications.firstIndex(where: { $0.id == id && $0.recipientID == me }) else { return .notFound }
        if let newState = call.string("state") { state.notifications[index].state = newState }
        return .ok(state.notificationJSON(state.notifications[index])).with(event: "notification.unread_count")
    }

    func markAllRead(me: String) -> MockReply {
        var count = 0
        for index in state.notifications.indices where state.notifications[index].recipientID == me && state.notifications[index].state == "unread" {
            state.notifications[index].state = "read"
            count += 1
        }
        return .ok(["updated_count": .number(Double(count))]).with(event: "notification.unread_count")
    }

    // MARK: - Search and tags

    func search(_ call: MockCall, me: String) -> MockReply {
        let q = (call.query["q"] ?? "").lowercased()
        let type = call.query["type"] ?? "messages"
        switch type {
        case "people":
            let people = state.users.values
                .filter { !$0.handle.isEmpty && ($0.handle.lowercased().contains(q) || $0.displayName.lowercased().contains(q)) }
                .sorted { $0.handle < $1.handle }
                .map { state.profileJSON($0.id, viewer: me) }
            return .ok(["type": "people", "data": .array(people), "page": ["next_cursor": nil, "has_more": false]])
        case "tags":
            let counts = state.messages.flatMap(\.tags).reduce(into: [String: Int]()) { $0[$1.lowercased(), default: 0] += 1 }
            let tags = counts.filter { $0.key.contains(q) }.sorted { $0.key < $1.key }
                .map { JSONValue.object(["tag": .string($0.key), "uses": .number(Double($0.value))]) }
            return .ok(["type": "tags", "data": .array(tags), "page": ["next_cursor": nil, "has_more": false]])
        default:
            let found = state.messages.filter { $0.status == "published" && state.canSee($0, viewer: me) && $0.content.lowercased().contains(q) }
            guard case .object(var page) = state.page(sortedJSON(found, me: me), cursor: call.query["cursor"], limit: 30) else {
                return .error(500, "internal", "")
            }
            page["type"] = "messages"
            return .ok(.object(page))
        }
    }

    func tagMessages(_ call: MockCall, me: String) -> MockReply {
        let tag = (call.segment(after: "tags") ?? "").lowercased()
        let found = state.messages.filter {
            $0.status == "published" && $0.visibility == "public" && $0.tags.map { $0.lowercased() }.contains(tag)
        }
        guard case .object(var page) = state.page(sortedJSON(found, me: me), cursor: call.query["cursor"], limit: 30) else {
            return .error(500, "internal", "")
        }
        page["tag"] = .string(tag)
        return .ok(.object(page))
    }
}
