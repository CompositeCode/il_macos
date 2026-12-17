import Foundation
import ILAPI

/// Runs a call and maps every failure to `ILError`.
func api<T>(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> T) async throws -> T {
    do { return try await work() } catch { throw ILError.from(error) }
}

public enum TimelineTab: String, CaseIterable, Sendable, Identifiable {
    case following, everything, mine, followers
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .following: "Following"
        case .everything: "Everything"
        case .mine: "Mine"
        case .followers: "Followers"
        }
    }
}

public enum ReportReason: String, CaseIterable, Sendable, Identifiable {
    case spam, harassment, misinformation, inappropriate, illegal, other
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// What the composer sends (SPECIFICATION.md 6.2).
public struct ComposeRequest: Sendable {
    public enum Kind: String, Sendable { case post, reply, quote }
    public var content: String
    public var kind: Kind = .post
    public var visibility = "public"
    public var orgID: String?
    public var contentWarning: String?
    public var extraTags: [String] = []
    public var parentID: String?
    public var subjectID: String?
    public var scheduledAt: Date?
    public var draftID: String?
    public var mediaIDs: [String] = []
    /// Connected accounts to cross-post to (public messages only).
    public var syndicationAccountIDs: [String] = []
    /// Reused on retry of the same user action (Idempotency-Key, 24 h).
    public var idempotencyKey = UUID().uuidString

    public init(content: String) { self.content = content }
}

/// Messages: timelines, compose, edit, delete, reactions, threads, drafts (SPECIFICATION.md 6).
public struct MessageService: Sendable {
    let client: Client

    public init(client: Client) { self.client = client }

    static func page(_ page: Schemas.MessagePage) throws -> Page<MessageItem> {
        Page(items: try page.data.map(MessageItem.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
    }

    public func timeline(_ tab: TimelineTab, cursor: String? = nil, limit: Int = 30) async throws -> Page<MessageItem> {
        try await api {
            let page = try await client.getTimeline(query: .init(limit: limit, cursor: cursor, tab: .init(rawValue: tab.rawValue)))
                .ok.body.json
            return try Self.page(page)
        }
    }

    public func updates(since id: String, tab: TimelineTab) async throws -> (count: Int, newestID: String?) {
        try await api {
            let result = try await client.getTimelineUpdates(query: .init(since: id, tab: .init(rawValue: tab.rawValue))).ok.body.json
            return (result.count, result.newestId)
        }
    }

    public func compose(_ request: ComposeRequest) async throws -> MessageItem {
        try await api {
            let tags = request.extraTags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let body = Operations.PostMessages.Input.Body.JsonPayload(
                content: request.content,
                contentWarning: request.contentWarning?.isEmpty == false ? request.contentWarning : nil,
                draftId: request.draftID,
                kind: .init(rawValue: request.kind.rawValue),
                mediaIds: request.mediaIDs.isEmpty ? nil : request.mediaIDs,
                orgId: request.orgID,
                parentId: request.parentID,
                scheduledAt: request.scheduledAt,
                subjectId: request.subjectID,
                syndication: request.syndicationAccountIDs.isEmpty || request.visibility != "public" ? nil
                    : .init(targets: request.syndicationAccountIDs.map { .init(accountId: $0) }),
                tags: tags.isEmpty ? nil : tags,
                visibility: .init(rawValue: request.visibility) ?? ._public
            )
            let created = try await client.postMessages(headers: .init(idempotencyKey: request.idempotencyKey), body: .json(body))
                .created.body.json
            return try MessageItem(created)
        }
    }

    public func message(_ id: String) async throws -> MessageItem {
        try await api { try MessageItem(try await client.getMessagesId(path: .init(id: id)).ok.body.json) }
    }

    public func edit(_ id: String, content: String, contentWarning: String?, visibility: String) async throws -> MessageItem {
        try await api {
            let body = Operations.PatchMessagesId.Input.Body.JsonPayload(
                content: content, contentWarning: contentWarning?.isEmpty == true ? nil : contentWarning,
                visibility: .init(rawValue: visibility)
            )
            return try MessageItem(try await client.patchMessagesId(path: .init(id: id), body: .json(body)).ok.body.json)
        }
    }

    public func delete(_ id: String) async throws {
        try await api { _ = try await client.deleteMessagesId(path: .init(id: id)).noContent }
    }

    public struct Edit: Identifiable, Sendable, Hashable {
        public var id: String
        public var content: String
        public var editedAt: Date?
    }

    /// Edit history, newest first, starting with the current version.
    public func editHistory(_ id: String) async throws -> [Edit] {
        try await api {
            let edits = try await client.getMessagesIdEdits(path: .init(id: id)).ok.body.json
            let current = Edit(id: "current", content: edits.current.content, editedAt: ISO8601.date(edits.current.editedAt))
            return [current] + edits.data.map { Edit(id: $0.id, content: $0.content, editedAt: ISO8601.date($0.editedAt)) }
        }
    }

    public func setDig(_ id: String, _ on: Bool) async throws -> (dug: Bool, digs: Int) {
        try await api {
            let state = on
                ? try await client.putMessagesIdDig(path: .init(id: id)).ok.body.json
                : try await client.deleteMessagesIdDig(path: .init(id: id)).ok.body.json
            return (state.dug, state.digs)
        }
    }

    public func setPush(_ id: String, _ on: Bool) async throws {
        try await api {
            if on { _ = try await client.postMessagesIdPush(path: .init(id: id), body: .json(.init())) }
            else { _ = try await client.deleteMessagesIdPush(path: .init(id: id)).noContent }
        }
    }

    public func setBookmark(_ id: String, _ on: Bool) async throws {
        try await api {
            if on { _ = try await client.putMeBookmarksMessageId(path: .init(messageId: id), body: .json(.init())).noContent }
            else { _ = try await client.deleteMeBookmarksMessageId(path: .init(messageId: id)).noContent }
        }
    }

    public func report(_ id: String, reason: ReportReason, detail: String?) async throws {
        try await api {
            _ = try await client.postMessagesIdReport(
                path: .init(id: id),
                body: .json(.init(detail: detail?.isEmpty == true ? nil : detail, reason: .init(rawValue: reason.rawValue) ?? .other))
            ).created
        }
    }

    /// `{ancestors, message, replies (tree, depth ≤ 6)}`.
    public func thread(_ id: String) async throws -> (ancestors: [MessageItem], message: MessageItem, replies: [MessageItem]) {
        try await api {
            let thread = try await client.getMessagesIdThread(path: .init(id: id)).ok.body.json
            return (try thread.ancestors.map(MessageItem.init), try MessageItem(thread.message), try thread.replies.map(MessageItem.init))
        }
    }

    public func bookmarks(cursor: String? = nil) async throws -> Page<MessageItem> {
        try await api { try Self.page(try await client.getMeBookmarks(query: .init(cursor: cursor)).ok.body.json) }
    }

    public func drafts(cursor: String? = nil) async throws -> Page<MessageItem> {
        try await api { try Self.page(try await client.getMeDrafts(query: .init(cursor: cursor)).ok.body.json) }
    }

    public func scheduled(cursor: String? = nil) async throws -> Page<MessageItem> {
        try await api { try Self.page(try await client.getMeScheduled(query: .init(cursor: cursor)).ok.body.json) }
    }

    public func saveDraft(id: String?, content: String) async throws -> MessageItem {
        try await api {
            if let id {
                return try MessageItem(try await client.patchMeDraftsId(path: .init(id: id), body: .json(.init(content: content))).ok.body.json)
            }
            return try MessageItem(try await client.postMeDrafts(body: .json(.init(content: content))).created.body.json)
        }
    }

    public func deleteDraft(_ id: String) async throws {
        try await api { _ = try await client.deleteMeDraftsId(path: .init(id: id)).noContent }
    }

    public func publishDraft(_ id: String, scheduledAt: Date? = nil) async throws -> MessageItem {
        try await api {
            try MessageItem(try await client.postMeDraftsIdPublish(path: .init(id: id), body: .json(.init(scheduledAt: scheduledAt))).ok.body.json)
        }
    }

    public func userMessages(_ userID: String, kind: String = "posts", cursor: String? = nil) async throws -> Page<MessageItem> {
        try await api {
            try Self.page(try await client.getUsersIdMessages(path: .init(id: userID), query: .init(cursor: cursor, kind: .init(rawValue: kind))).ok.body.json)
        }
    }

    public func tagMessages(_ tag: String, cursor: String? = nil) async throws -> Page<MessageItem> {
        try await api {
            let page = try await client.getTagsTagMessages(path: .init(tag: tag), query: .init(cursor: cursor)).ok.body.json
            return Page(items: try page.data.map(MessageItem.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    public func setTagFollow(_ tag: String, _ on: Bool) async throws {
        try await api {
            if on { _ = try await client.putMeTagFollowsTag(path: .init(tag: tag)).noContent }
            else { _ = try await client.deleteMeTagFollowsTag(path: .init(tag: tag)).noContent }
        }
    }

    public func followedTags() async throws -> [String] {
        try await api { try await client.getMeTagFollows().ok.body.json.data.map(\.tag) }
    }

    public func search(_ query: String) async throws -> [MessageItem] {
        try await api {
            let results = try await client.getSearch(query: .init(q: query, _type: .messages)).ok.body.json
            guard case .case1(let messages) = results else { return [] }
            return try messages.data.map(MessageItem.init)
        }
    }
}

/// People: profiles, following, suggestions, safety (SPECIFICATION.md 10).
public struct PeopleService: Sendable {
    let client: Client

    public init(client: Client) { self.client = client }

    public func profile(_ idOrHandle: String) async throws -> PersonItem {
        try await api { try PersonItem(try await client.getUsersIdOrHandle(path: .init(idOrHandle: idOrHandle)).ok.body.json) }
    }

    /// Returns `accepted` or `pending` (private accounts).
    public func follow(_ id: String) async throws -> String {
        try await api { try await client.postUsersIdFollow(path: .init(id: id)).ok.body.json.status.rawValue }
    }

    public func unfollow(_ id: String) async throws {
        try await api { _ = try await client.deleteUsersIdFollow(path: .init(id: id)).noContent }
    }

    public func suggestions() async throws -> [PersonItem] {
        try await api { try await client.getUsersSuggestions().ok.body.json.data.map(PersonItem.init) }
    }

    public func followers(_ id: String) async throws -> [PersonItem] {
        try await api { try await client.getUsersIdFollowers(path: .init(id: id)).ok.body.json.data.map(PersonItem.init) }
    }

    public func following(_ id: String) async throws -> [PersonItem] {
        try await api { try await client.getUsersIdFollowing(path: .init(id: id)).ok.body.json.data.map(PersonItem.init) }
    }

    public func search(_ query: String) async throws -> [PersonItem] {
        try await api {
            let results = try await client.getSearch(query: .init(q: query, _type: .people)).ok.body.json
            guard case .case2(let people) = results else { return [] }
            return try people.data.map(PersonItem.init)
        }
    }

    /// Incoming or outgoing follow requests (`?direction=`).
    public func followRequests(incoming: Bool) async throws -> [PersonItem] {
        try await api {
            try await client.getMeFollowRequests(query: .init(direction: incoming ? .incoming : .outgoing)).ok.body.json.data.map(PersonItem.init)
        }
    }

    public func followRequestCount() async throws -> Int {
        try await api { try await client.getMeFollowRequestsCount().ok.body.json.incoming }
    }

    public func answerFollowRequest(_ userID: String, approve: Bool) async throws {
        try await api {
            if approve { _ = try await client.postMeFollowRequestsUsrApprove(path: .init(usr: userID)).ok }
            else { _ = try await client.postMeFollowRequestsUsrReject(path: .init(usr: userID)).noContent }
        }
    }

    public func removeFollower(_ userID: String) async throws {
        try await api { _ = try await client.deleteMeFollowersId(path: .init(id: userID)).noContent }
    }

    public func setMute(_ id: String, _ on: Bool) async throws {
        try await api {
            if on { _ = try await client.putMeMutesId(path: .init(id: id), body: .json(.init())).noContent }
            else { _ = try await client.deleteMeMutesId(path: .init(id: id)).noContent }
        }
    }

    public func setBlock(_ id: String, _ on: Bool) async throws {
        try await api {
            if on { _ = try await client.putMeBlocksId(path: .init(id: id)).noContent }
            else { _ = try await client.deleteMeBlocksId(path: .init(id: id)).noContent }
        }
    }

    public func report(_ id: String, reason: ReportReason, detail: String?) async throws {
        try await api {
            _ = try await client.postUsersIdReport(
                path: .init(id: id),
                body: .json(.init(detail: detail, reason: .init(rawValue: reason.rawValue) ?? .other))
            ).created
        }
    }
}

/// The notification inbox (SPECIFICATION.md 11).
public struct NotificationService: Sendable {
    let client: Client

    public init(client: Client) { self.client = client }

    public func list(unreadOnly: Bool = false, cursor: String? = nil) async throws -> Page<NotificationItem> {
        try await api {
            let page = try await client.getNotifications(query: .init(state: unreadOnly ? .unread : nil, cursor: cursor)).ok.body.json
            return Page(items: try page.data.map(NotificationItem.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    public func unreadCount() async throws -> Int {
        try await api { try await client.getNotificationsUnreadCount().ok.body.json.unread }
    }

    public func mark(_ id: String, state: String) async throws -> NotificationItem {
        try await api {
            try NotificationItem(try await client.patchNotificationsId(path: .init(id: id), body: .json(.init(state: .init(rawValue: state) ?? .read))).ok.body.json)
        }
    }

    public func markAllRead() async throws {
        try await api { _ = try await client.postNotificationsMarkRead(body: .json(.init(before: .now))).ok }
    }
}

public extension Session {
    var messages: MessageService { MessageService(client: client) }
    var people: PeopleService { PeopleService(client: client) }
    var notifications: NotificationService { NotificationService(client: client) }
}

/// Preferences and privacy settings (`GET`/`PATCH /v1/me/settings`; SPECIFICATION.md 13.4, 13.6).
public struct SettingsService: Sendable {
    let client: Client

    public init(client: Client) { self.client = client }

    /// Writes any subset of per-app keys (`theme`, `locale` and `timezone` are SubstratalApps-owned).
    public func patch(_ values: [String: JSONValue]) async throws -> Schemas.Settings {
        try await api {
            let payload = try JSONDecoder().decode(
                Operations.PatchMeSettings.Input.Body.JsonPayload.self,
                from: JSONEncoder().encode(JSONValue.object(values))
            )
            return try await client.patchMeSettings(body: .json(payload)).ok.body.json
        }
    }
}

public extension Session {
    var settingsService: SettingsService { SettingsService(client: client) }

    /// Applies a settings change and keeps the session's copy current.
    func updateSettings(_ values: [String: JSONValue]) async throws {
        let updated = try await settingsService.patch(values)
        replaceSettings(updated)
    }
}
