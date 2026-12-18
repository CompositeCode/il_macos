import Foundation
import ILAPI

/// Re-decodes any generated value into a view model with the same JSON keys. Timeline messages,
/// thread replies and quoted subjects are different generated types with one shape, so the UI
/// works with a single `MessageItem`.
enum Remap {
    static func decode<T: Decodable>(_ type: T.Type, from value: some Encodable) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }
}

/// A message as the UI shows it (timeline row, thread node, quoted subject).
public struct MessageItem: Decodable, Identifiable, Hashable, Sendable {
    public struct Author: Decodable, Hashable, Sendable {
        public var id: String
        public var handle: String
        public var displayName: String
        enum CodingKeys: String, CodingKey { case id, handle, displayName = "display_name" }
    }

    public struct Counts: Decodable, Hashable, Sendable {
        public var replies = 0, digs = 0, pushes = 0, quotes = 0
    }

    public struct Viewer: Decodable, Hashable, Sendable {
        public var dug = false, pushed = false, bookmarked = false
    }

    public struct Tag: Decodable, Hashable, Sendable {
        public var tag: String
        public var display: String
    }

    public var id: String
    public var kind: String
    public var author: Author?
    public var visibility: String
    public var status: String
    public var content: String
    public var contentWarning: String?
    public var tags: [Tag]
    public var counts: Counts
    public var viewer: Viewer
    public var edited: Bool
    public var createdAt: Date?
    public var publishedAt: Date?
    public var scheduledAt: Date?
    public var route: String
    public var parentID: String?
    public var subjectID: String?
    public var orgID: String?
    public var deleted: Bool
    public var depth: Int
    public var hasMoreReplies: Bool
    public var replies: [MessageItem]
    public var subject: Box<MessageItem>?

    /// Indirection for the quoted subject (one level deep).
    public final class Box<Value: Hashable & Sendable & Decodable>: Decodable, Hashable, @unchecked Sendable {
        public let value: Value
        public init(_ value: Value) { self.value = value }
        public required init(from decoder: any Decoder) throws { value = try Value(from: decoder) }
        public static func == (lhs: Box, rhs: Box) -> Bool { lhs.value == rhs.value }
        public func hash(into hasher: inout Hasher) { hasher.combine(value) }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, author, visibility, status, content, tags, counts, viewer, edited, route, deleted, depth, replies, subject
        case contentWarning = "content_warning", createdAt = "created_at", publishedAt = "published_at"
        case scheduledAt = "scheduled_at", parentID = "parent_id", subjectID = "subject_id", orgID = "org_id"
        case hasMoreReplies = "has_more_replies"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "post"
        author = try c.decodeIfPresent(Author.self, forKey: .author)
        visibility = try c.decodeIfPresent(String.self, forKey: .visibility) ?? "public"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? (deleted ? "deleted" : "published")
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        contentWarning = try c.decodeIfPresent(String.self, forKey: .contentWarning)
        tags = try c.decodeIfPresent([Tag].self, forKey: .tags) ?? []
        counts = try c.decodeIfPresent(Counts.self, forKey: .counts) ?? Counts()
        viewer = try c.decodeIfPresent(Viewer.self, forKey: .viewer) ?? Viewer()
        edited = try c.decodeIfPresent(Bool.self, forKey: .edited) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        publishedAt = try c.decodeIfPresent(Date.self, forKey: .publishedAt)
        scheduledAt = try c.decodeIfPresent(Date.self, forKey: .scheduledAt)
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        subjectID = try c.decodeIfPresent(String.self, forKey: .subjectID)
        orgID = try c.decodeIfPresent(String.self, forKey: .orgID)
        depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 0
        hasMoreReplies = try c.decodeIfPresent(Bool.self, forKey: .hasMoreReplies) ?? false
        replies = try c.decodeIfPresent([MessageItem].self, forKey: .replies) ?? []
        subject = try c.decodeIfPresent(Box<MessageItem>.self, forKey: .subject)
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(MessageItem.self, from: value)
    }

    public var displayDate: Date? { publishedAt ?? scheduledAt ?? createdAt }
    public var isPublic: Bool { visibility == "public" }
    public var isReply: Bool { kind == "reply" }

    /// Visibility can only be narrowed after posting (SPECIFICATION.md 6.6).
    public var narrowerVisibilities: [String] {
        let order = ["public", "followers", "private"]
        guard let index = order.firstIndex(of: visibility) else { return [visibility] }
        return Array(order[index...])
    }
}

/// A person as the UI shows them (profile header, people lists, search results).
public struct PersonItem: Decodable, Identifiable, Hashable, Sendable {
    public struct Counts: Decodable, Hashable, Sendable {
        public var followers = 0, following = 0, messages = 0
    }

    public struct Viewer: Decodable, Hashable, Sendable {
        public var following = "none"
        public var followedBy = false
        public var blocking = false
        public var muting = false
        enum CodingKeys: String, CodingKey { case following, blocking, muting, followedBy = "followed_by" }
    }

    public var id: String
    public var handle: String
    public var displayName: String
    public var bio: String?
    public var pronouns: String?
    public var location: String?
    public var isPrivate: Bool
    public var redacted: Bool
    public var counts: Counts
    public var viewer: Viewer?
    public var links: [String]
    public var avatarURL: URL?

    enum CodingKeys: String, CodingKey {
        case id, handle, bio, pronouns, redacted, counts, viewer, links
        case displayName = "display_name", location = "location_label", isPrivate = "is_private", avatarURL = "avatar_url"
    }

    struct Link: Decodable { var url: String }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.decode(String.self, forKey: .handle)
        displayName = try c.decode(String.self, forKey: .displayName)
        bio = try c.decodeIfPresent(String.self, forKey: .bio)
        pronouns = try c.decodeIfPresent(String.self, forKey: .pronouns)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        redacted = try c.decodeIfPresent(Bool.self, forKey: .redacted) ?? false
        counts = try c.decodeIfPresent(Counts.self, forKey: .counts) ?? Counts()
        viewer = try c.decodeIfPresent(Viewer.self, forKey: .viewer)
        links = (try c.decodeIfPresent([Link].self, forKey: .links) ?? []).map(\.url)
        avatarURL = (try? c.decodeIfPresent(String.self, forKey: .avatarURL)).flatMap { $0 }.flatMap(URL.init(string:))
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(PersonItem.self, from: value)
    }

    public var isFollowing: Bool { viewer?.following == "accepted" }
    public var isRequested: Bool { viewer?.following == "pending" }
}

/// A notification in the inbox.
public struct NotificationItem: Decodable, Identifiable, Hashable, Sendable {
    public struct Actor: Decodable, Hashable, Sendable {
        public var id: String
        public var handle: String
        public var displayName: String
        enum CodingKeys: String, CodingKey { case id, handle, displayName = "display_name" }
    }

    public var id: String
    public var category: String
    public var title: String
    public var body: String?
    public var route: String
    public var state: String
    public var createdAt: Date?
    public var actors: [Actor]

    enum CodingKeys: String, CodingKey {
        case id, category, title, body, route, state, actors
        case createdAt = "created_at"
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(NotificationItem.self, from: value)
    }

    public var isUnread: Bool { state == "unread" }

    /// Inbox filter groups (SPECIFICATION.md 11.1).
    public var group: String {
        switch category {
        case "message.mention", "list.mention", "doc.mention": return "mentions"
        case "social.follow", "social.follow_request", "social.follow_approved": return "follows"
        case let value where value.hasPrefix("message."): return "messages"
        case let value where value.hasPrefix("list.") || value.hasPrefix("doc.") || value.hasPrefix("share."): return "lists-documents"
        case let value where value.hasPrefix("account.") || value.hasPrefix("moderation.") || value.hasPrefix("integration."):
            return "account"
        default: return "other"
        }
    }
}

/// A page of results with its cursor (`{data, page: {next_cursor, has_more}}`).
public struct Page<Item: Sendable>: Sendable {
    public var items: [Item]
    public var nextCursor: String?
    public var hasMore: Bool

    public init(items: [Item], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}
