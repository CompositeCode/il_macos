import Foundation
import ILAPI

// Direct messages: models and service (SPECIFICATION.md 9).

/// A person in a conversation (or a recipient search result).
public struct DMPerson: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var handle: String?
    public var displayName: String?
    public var inactive: Bool
    /// Left the conversation (it is in their trash).
    public var left: Bool
    /// Their read marker, for **Seen** receipts.
    public var lastReadMessageID: String?

    enum CodingKeys: String, CodingKey {
        case id, handle, inactive, left
        case displayName = "display_name", lastReadMessageID = "last_read_message_id"
    }

    public init(id: String, handle: String?, displayName: String?, inactive: Bool = false, left: Bool = false, lastReadMessageID: String? = nil) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.inactive = inactive
        self.left = left
        self.lastReadMessageID = lastReadMessageID
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        inactive = try c.decodeIfPresent(Bool.self, forKey: .inactive) ?? false
        left = try c.decodeIfPresent(Bool.self, forKey: .left) ?? false
        lastReadMessageID = try c.decodeIfPresent(String.self, forKey: .lastReadMessageID)
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(DMPerson.self, from: value)
    }

    /// Display name, falling back to the handle (deleted accounts have neither).
    public var name: String { displayName ?? handle.map { "@\($0)" } ?? "Former member" }
}

/// A conversation in the inbox or trash.
public struct DMConversation: Decodable, Identifiable, Hashable, Sendable {
    public struct LastMessage: Decodable, Hashable, Sendable {
        public var id: String
        public var senderID: String
        public var excerpt: String
        public var mediaCount: Int
        public var createdAt: Date?

        enum CodingKeys: String, CodingKey {
            case id, excerpt
            case senderID = "sender_id", mediaCount = "media_count", createdAt = "created_at"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            senderID = try c.decode(String.self, forKey: .senderID)
            excerpt = try c.decodeIfPresent(String.self, forKey: .excerpt) ?? ""
            mediaCount = try c.decodeIfPresent(Int.self, forKey: .mediaCount) ?? 0
            createdAt = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .createdAt))
        }
    }

    public var id: String
    public var kind: String
    public var title: String?
    /// Everyone, including me.
    public var participants: [DMPerson]
    /// Participant IDs other than me.
    public var others: [String]
    public var lastMessage: LastMessage?
    public var lastMessageAt: Date?
    public var unread: Int
    public var mutedUntil: Date?
    /// I left it (it is in my trash).
    public var left: Bool
    public var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, participants, others, unread, left
        case lastMessage = "last_message", lastMessageAt = "last_message_at", mutedUntil = "muted_until", createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "direct"
        title = try c.decodeIfPresent(String.self, forKey: .title)
        participants = try c.decodeIfPresent([DMPerson].self, forKey: .participants) ?? []
        others = try c.decodeIfPresent([String].self, forKey: .others) ?? []
        lastMessage = try c.decodeIfPresent(LastMessage.self, forKey: .lastMessage)
        lastMessageAt = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .lastMessageAt))
        unread = try c.decodeIfPresent(Int.self, forKey: .unread) ?? 0
        mutedUntil = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .mutedUntil))
        left = try c.decodeIfPresent(Bool.self, forKey: .left) ?? false
        createdAt = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .createdAt))
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(DMConversation.self, from: value)
    }

    public var isGroup: Bool { kind == "group" }

    /// `muted_until` in the future (`9999-12-31` means indefinitely).
    public func isMuted(at now: Date = .now) -> Bool { (mutedUntil ?? .distantPast) > now }

    /// The other participants, in the server's order.
    public var otherParticipants: [DMPerson] {
        let ids = Set(others)
        return participants.filter { ids.contains($0.id) }
    }

    /// Group name, or the other participants' names.
    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        let names = otherParticipants.map(\.name)
        return names.isEmpty ? "Just you" : names.joined(separator: ", ")
    }

    public func participant(_ id: String) -> DMPerson? { participants.first { $0.id == id } }

    /// Whether everyone else still in the conversation has read up to `messageID` (**Seen**).
    /// Message IDs are time-ordered, so comparing them compares send order.
    public func isSeen(_ messageID: String) -> Bool {
        let readers = otherParticipants.filter { !$0.left }
        guard !readers.isEmpty else { return false }
        return readers.allSatisfy { ($0.lastReadMessageID ?? "") >= messageID }
    }

    /// Applies a `dm.read` event.
    public mutating func applyRead(userID: String, lastReadMessageID: String) {
        guard let index = participants.firstIndex(where: { $0.id == userID }) else { return }
        // Read markers only move forward.
        if (participants[index].lastReadMessageID ?? "") < lastReadMessageID {
            participants[index].lastReadMessageID = lastReadMessageID
        }
    }
}

/// One direct message.
public struct DMMessage: Decodable, Identifiable, Hashable, Sendable {
    public struct Reaction: Decodable, Hashable, Sendable, Identifiable {
        public var emoji: String
        public var count: Int
        public var mine: Bool
        public var id: String { emoji }

        public init(emoji: String, count: Int, mine: Bool) {
            self.emoji = emoji
            self.count = count
            self.mine = mine
        }
    }

    public struct Attachment: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var kind: String
        public var altText: String?
        public var url: String
        enum CodingKeys: String, CodingKey { case id, kind, url, altText = "alt_text" }
    }

    public var id: String
    public var conversationID: String
    public var senderID: String
    public var replyToID: String?
    public var body: String
    /// Unsent by the sender for everyone.
    public var deleted: Bool
    public var media: [Attachment]
    public var reactions: [Reaction]
    public var editedAt: Date?
    public var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, body, deleted, media, reactions
        case conversationID = "conversation_id", senderID = "sender_id", replyToID = "reply_to_id"
        case editedAt = "edited_at", createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        conversationID = try c.decode(String.self, forKey: .conversationID)
        senderID = try c.decode(String.self, forKey: .senderID)
        replyToID = try c.decodeIfPresent(String.self, forKey: .replyToID)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        media = try c.decodeIfPresent([Attachment].self, forKey: .media) ?? []
        reactions = try c.decodeIfPresent([Reaction].self, forKey: .reactions) ?? []
        editedAt = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .editedAt))
        createdAt = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .createdAt))
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(DMMessage.self, from: value)
    }

    public var isEdited: Bool { editedAt != nil }

    /// The sender can edit for `window` after sending (`limits.dm_edit_window_minutes`, 15).
    public func editDeadline(window: TimeInterval = DMLimits.editWindow) -> Date? {
        createdAt.map { $0.addingTimeInterval(window) }
    }

    /// Seconds left to edit, or nil when this isn't mine or the window has closed.
    public func editTimeRemaining(me: String, now: Date = .now, window: TimeInterval = DMLimits.editWindow) -> TimeInterval? {
        guard senderID == me, !deleted, let deadline = editDeadline(window: window) else { return nil }
        let remaining = deadline.timeIntervalSince(now)
        return remaining > 0 ? remaining : nil
    }

    /// Toggles my reaction locally (applied before the server answers, then replaced by its copy).
    public mutating func toggleReaction(_ emoji: String) {
        if let index = reactions.firstIndex(where: { $0.emoji == emoji }) {
            reactions[index].mine.toggle()
            reactions[index].count += reactions[index].mine ? 1 : -1
            if reactions[index].count <= 0 { reactions.remove(at: index) }
        } else {
            reactions.append(Reaction(emoji: emoji, count: 1, mine: true))
        }
    }
}

/// A message in my DM trash (`GET /v1/dm/messages/deleted`), restorable for 30 days.
public struct DMTrashedMessage: Decodable, Identifiable, Hashable, Sendable {
    public struct Conversation: Decodable, Hashable, Sendable {
        public var id: String
        public var kind: String
        public var title: String?
        public var participants: [DMPerson]
    }

    public var message: DMMessage
    public var deletedAt: Date?
    public var conversation: Conversation
    public var id: String { message.id }

    enum CodingKeys: String, CodingKey { case conversation, deletedAt = "deleted_at" }

    public init(from decoder: any Decoder) throws {
        message = try DMMessage(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deletedAt = ISO8601.date(try c.decodeIfPresent(String.self, forKey: .deletedAt))
        conversation = try c.decode(Conversation.self, forKey: .conversation)
    }

    public init(_ value: some Encodable) throws {
        self = try Remap.decode(DMTrashedMessage.self, from: value)
    }

    /// Group name or the other participants' names.
    public func conversationTitle(me: String) -> String {
        if let title = conversation.title, !title.isEmpty { return title }
        let names = conversation.participants.filter { $0.id != me }.map(\.name)
        return names.isEmpty ? "Conversation" : names.joined(separator: ", ")
    }
}

/// `GET /v1/dm/eligibility/{userId}`: whether I can message someone, and why not.
public struct DMEligibility: Hashable, Sendable {
    public var allowed: Bool
    public var reason: String?

    public init(allowed: Bool, reason: String?) {
        self.allowed = allowed
        self.reason = reason
    }

    /// Tooltip for a disabled **Message** button.
    public var explanation: String? {
        guard !allowed else { return nil }
        switch reason {
        case "recipient_follows_only": return "This person only accepts messages from people they follow."
        case "mutuals_only": return "This person only accepts messages from people who follow each other."
        default: return "You can't message this person."
        }
    }
}

/// The five DM report reasons the website offers (SPECIFICATION.md 9.4), mapped onto the
/// contract's shared reason enum (which has no separate "hateful conduct" value).
public enum DMReportReason: String, CaseIterable, Sendable, Identifiable {
    case spam, harassment, hateful, illegal, other
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .spam: "Spam"
        case .harassment: "Harassment or bullying"
        case .hateful: "Hateful conduct"
        case .illegal: "Illegal content"
        case .other: "Something else"
        }
    }

    /// The `reason` sent to `POST /v1/dm/conversations/{id}/report`.
    public var wireValue: String {
        switch self {
        case .hateful: "inappropriate"
        default: rawValue
        }
    }
}

public enum DMFolder: String, CaseIterable, Sendable, Identifiable {
    case inbox, trash
    public var id: String { rawValue }
    public var title: String { self == .inbox ? "Inbox" : "Trash" }
}

/// Limits from `limits` in capabilities; these defaults match the published values.
public enum DMLimits {
    public static let editWindow: TimeInterval = 15 * 60
    public static let length = 10_000
    public static let groupParticipants = 32
    public static let typingInterval: TimeInterval = 3
    public static let typingDisplay: TimeInterval = 6
}

/// What the DM composer sends.
public struct DMSendRequest: Sendable {
    public var body: String
    public var replyToID: String?
    public var mediaIDs: [String] = []
    /// Reused on retry of the same send (Idempotency-Key, 24 h).
    public var idempotencyKey = UUID().uuidString

    public init(body: String, replyToID: String? = nil) {
        self.body = body
        self.replyToID = replyToID
    }
}

/// Allows one `dm.typing` publish every 3 s while typing (SPECIFICATION.md 3.3, step 8).
public struct TypingThrottle: Sendable {
    public var interval: TimeInterval
    private var last: Date?

    public init(interval: TimeInterval = DMLimits.typingInterval) { self.interval = interval }

    /// True when a publish is allowed now (and records it).
    public mutating func shouldPublish(at now: Date = .now) -> Bool {
        if let last, now.timeIntervalSince(last) < interval { return false }
        last = now
        return true
    }

    public mutating func reset() { last = nil }
}

/// Direct messages: conversations, messages, reactions, read state, trash (SPECIFICATION.md 9).
public struct DirectMessageService: Sendable {
    let client: Client

    public init(client: Client) { self.client = client }

    // MARK: Conversations

    /// Newest activity first; `.trash` lists conversations I left.
    public func conversations(_ folder: DMFolder = .inbox, cursor: String? = nil, limit: Int = 25) async throws -> Page<DMConversation> {
        try await api {
            let page = try await client.getDmConversations(query: .init(folder: .init(rawValue: folder.rawValue), limit: limit, cursor: cursor))
                .ok.body.json
            return Page(items: try page.data.map(DMConversation.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    public func conversation(_ id: String) async throws -> DMConversation {
        try await api { try DMConversation(try await client.getDmConversationsId(path: .init(id: id)).ok.body.json) }
    }

    /// Starts a conversation. One other person makes a direct conversation, de-duplicated per pair
    /// (`existing` is true when the server returned the one we already had); more make a group.
    public func start(with participantIDs: [String], title: String? = nil) async throws -> (conversation: DMConversation, existing: Bool) {
        try await api {
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = Operations.PostDmConversations.Input.Body.JsonPayload(
                participantIds: participantIDs,
                title: participantIDs.count > 1 && trimmed?.isEmpty == false ? trimmed : nil
            )
            switch try await client.postDmConversations(body: .json(body)) {
            case .ok(let ok): return (try DMConversation(try ok.body.json), true)
            case .created(let created): return (try DMConversation(try created.body.json), false)
            case let other: throw ILError.unexpectedResponse(other)
            }
        }
    }

    /// Renames a group (`422 groups_only` for direct conversations).
    public func rename(_ id: String, title: String) async throws -> DMConversation {
        try await api {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return try DMConversation(try await client.patchDmConversationsId(path: .init(id: id), body: .json(.init(title: trimmed))).ok.body.json)
        }
    }

    /// Mutes indefinitely, or unmutes.
    public func setMuted(_ id: String, _ muted: Bool) async throws -> DMConversation {
        try await api {
            try DMConversation(try await client.patchDmConversationsId(path: .init(id: id), body: .json(.init(mute: muted))).ok.body.json)
        }
    }

    /// Leaves the conversation (it moves to Trash).
    public func leave(_ id: String) async throws {
        try await api { _ = try await client.postDmConversationsIdLeave(path: .init(id: id)).noContent }
    }

    public func report(_ id: String, reason: DMReportReason, detail: String?, messageIDs: [String] = []) async throws {
        try await api {
            let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = Operations.PostDmConversationsIdReport.Input.Body.JsonPayload(
                detail: trimmed?.isEmpty == false ? trimmed : nil,
                messageIds: messageIDs.isEmpty ? nil : Array(messageIDs.prefix(20)),
                reason: .init(rawValue: reason.wireValue) ?? .other
            )
            _ = try await client.postDmConversationsIdReport(path: .init(id: id), body: .json(body)).created
        }
    }

    // MARK: Messages

    /// A page of messages, **newest first**; pass `nextCursor` back for older ones.
    public func messages(in conversationID: String, cursor: String? = nil, limit: Int = 50) async throws -> Page<DMMessage> {
        try await api {
            let page = try await client.getDmConversationsIdMessages(path: .init(id: conversationID), query: .init(limit: limit, cursor: cursor))
                .ok.body.json
            return Page(items: try page.data.map(DMMessage.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    /// Messages newer than `messageID`, **oldest first** (catch-up after a realtime hint or gap).
    public func messages(in conversationID: String, after messageID: String, limit: Int = 100) async throws -> Page<DMMessage> {
        try await api {
            let page = try await client.getDmConversationsIdMessages(path: .init(id: conversationID), query: .init(limit: limit, after: messageID))
                .ok.body.json
            return Page(items: try page.data.map(DMMessage.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    public func send(_ request: DMSendRequest, in conversationID: String) async throws -> DMMessage {
        try await api {
            let body = Operations.PostDmConversationsIdMessages.Input.Body.JsonPayload(
                body: request.body,
                mediaIds: request.mediaIDs.isEmpty ? nil : request.mediaIDs,
                replyToId: request.replyToID
            )
            let sent = try await client.postDmConversationsIdMessages(
                path: .init(id: conversationID), headers: .init(idempotencyKey: request.idempotencyKey), body: .json(body)
            ).created.body.json
            return try DMMessage(sent)
        }
    }

    /// Edits my message within 15 minutes of sending (`409 edit_window_closed` after).
    public func edit(_ messageID: String, body: String) async throws -> DMMessage {
        try await api { try DMMessage(try await client.patchDmMessagesId(path: .init(id: messageID), body: .json(.init(body: body))).ok.body.json) }
    }

    /// Delete for me: moves the message to my trash; others keep their copy. ("Delete for
    /// everyone" isn't offered in 1.0, decisions.md D-23.)
    public func deleteForMe(_ messageID: String) async throws {
        try await api { _ = try await client.deleteDmMessagesId(path: .init(id: messageID), query: .init(_for: .me)).noContent }
    }

    public func restore(_ messageID: String) async throws -> DMMessage {
        try await api { try DMMessage(try await client.postDmMessagesIdRestore(path: .init(id: messageID)).ok.body.json) }
    }

    /// My trashed messages, newest-deleted first.
    public func trashedMessages(cursor: String? = nil) async throws -> Page<DMTrashedMessage> {
        try await api {
            let page = try await client.getDmMessagesDeleted(query: .init(cursor: cursor)).ok.body.json
            return Page(items: try page.data.map(DMTrashedMessage.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    /// Adds or removes my reaction; returns the message with updated `reactions`.
    public func setReaction(_ emoji: String, on messageID: String, _ on: Bool) async throws -> DMMessage {
        try await api {
            let message = on
                ? try await client.putDmMessagesIdReactionsEmoji(path: .init(id: messageID, emoji: emoji)).ok.body.json
                : try await client.deleteDmMessagesIdReactionsEmoji(path: .init(id: messageID, emoji: emoji)).ok.body.json
            return try DMMessage(message)
        }
    }

    /// Moves my read marker forward (never back).
    public func markRead(_ conversationID: String, upTo messageID: String) async throws {
        try await api {
            _ = try await client.postDmConversationsIdRead(path: .init(id: conversationID), body: .json(.init(lastReadMessageId: messageID))).noContent
        }
    }

    // MARK: People and counts

    /// Up to 20 people I can message, matching `query` by handle prefix or display name.
    public func recipients(matching query: String) async throws -> [DMPerson] {
        try await api {
            try await client.getDmRecipients(query: .init(q: String(query.prefix(60)))).ok.body.json.data.map(DMPerson.init)
        }
    }

    public func eligibility(_ userID: String) async throws -> DMEligibility {
        try await api {
            let result = try await client.getDmEligibilityUserId(path: .init(userId: userID)).ok.body.json
            return DMEligibility(allowed: result.allowed, reason: result.reason?.rawValue)
        }
    }

    /// Unread messages (muted conversations excluded) and conversations with unread messages.
    public func unreadCount() async throws -> (unread: Int, conversations: Int) {
        try await api {
            let count = try await client.getDmUnreadCount().ok.body.json
            return (count.unread, count.conversations)
        }
    }
}

public extension Session {
    var directMessages: DirectMessageService { DirectMessageService(client: client) }

    /// Publishes `dm.typing` to `dm/{id}/typing` (callers throttle with `TypingThrottle`).
    func publishTyping(in conversationID: String) async {
        let data: JSONValue = ["user_id": .string(me.id), "usr": .string(me.substratalUserId), "handle": .optional(me.handle)]
        await realtime.publish(channel: "dm/\(conversationID)/typing", type: "dm.typing", data: data)
    }
}

extension ILError {
    static func unexpectedResponse(_ output: some Sendable) -> ILError {
        ILError(kind: .unexpected, message: "InterlinedList answered in a way this version of the app doesn't expect.",
                debugDetail: String(describing: output))
    }
}
