import Foundation
import ILCore

/// A direct-message conversation in the mock API.
struct MockConversation {
    var id: String
    var kind: String                         // direct | group
    var title: String?
    var participants: [String]               // everyone, in join order
    var left: Set<String> = []
    var readMarkers: [String: String] = [:]  // user id → last read message id
    var mutedUntil: [String: Date] = [:]     // user id → muted until
    var createdAt: Date
    var reports: [(userID: String, reason: String, detail: String?)] = []

    func isParticipant(_ userID: String) -> Bool { participants.contains(userID) }
    func isActive(_ userID: String) -> Bool { participants.contains(userID) && !left.contains(userID) }
}

/// One direct message in the mock API.
struct MockDM {
    struct Reaction {
        var emoji: String
        var users: [String]
    }

    var id: String
    var conversationID: String
    var senderID: String
    var replyToID: String?
    var body: String
    var media: [String] = []
    var unsent = false
    var createdAt: Date
    var editedAt: Date?
    var reactions: [Reaction] = []
    var trashedAt: [String: Date] = [:]      // user id → when they moved it to their trash
}

/// DM data, kept beside `MockState` (one stored property there) and seeded on first use.
/// DM timestamps use the real clock so the 15-minute edit window behaves as it does live.
final class MockDMStore: @unchecked Sendable {
    var seeded = false
    var conversations: [MockConversation] = []
    var messages: [MockDM] = []

    static let editWindow: TimeInterval = 15 * 60
    static let mutedForever = Date(timeIntervalSince1970: 253_402_214_400) // 9999-12-31T00:00:00Z
}

extension MockState {
    /// The DM store, seeded the first time anything touches DMs. Call under `lock`.
    var dms: MockDMStore {
        if !dm.seeded {
            dm.seeded = true
            seedDirectMessages()
        }
        return dm
    }

    // MARK: - Seed

    /// Ada has a one-to-one with Grace (one unread) and a group with Grace and Linus.
    /// Linus accepts messages from anyone; everyone else keeps the default (mutuals).
    private func seedDirectMessages() {
        guard let ada = user(handleOrID: "ada")?.id, let grace = user(handleOrID: "grace")?.id,
              let linus = user(handleOrID: "linus")?.id else { return }
        settings[linus, default: [:]]["dm_policy"] = "anyone"
        let now = Date()

        let group = openConversation(kind: "group", title: "Science Club", participants: [linus, ada, grace],
                                     at: now.addingTimeInterval(-26 * 3600))
        let welcome = addDM(group, from: linus, "Welcome to the **Science Club**!", at: now.addingTimeInterval(-25 * 3600))
        _ = addDM(group, from: grace, "Glad to be here.", at: now.addingTimeInterval(-24.9 * 3600))
        let adaGroup = addDM(group, from: ada, "Same here. Bring questions.", at: now.addingTimeInterval(-24.8 * 3600))
        if let index = conversationIndex(group) {
            dm.conversations[index].readMarkers = [ada: adaGroup, grace: adaGroup, linus: welcome]
        }

        let direct = openConversation(kind: "direct", title: nil, participants: [grace, ada], at: now.addingTimeInterval(-3 * 3600))
        _ = addDM(direct, from: grace, "Did you get my notes on the compiler?", at: now.addingTimeInterval(-3 * 3600))
        let adaReply = addDM(direct, from: ada, "Yes, reading them tonight.", at: now.addingTimeInterval(-2.9 * 3600))
        let unread = addDM(direct, from: grace, "Let me know what you think of section two.", at: now.addingTimeInterval(-2 * 3600))
        if let index = conversationIndex(direct) {
            dm.conversations[index].readMarkers = [ada: adaReply, grace: unread]
        }
    }

    @discardableResult
    func openConversation(kind: String, title: String?, participants: [String], at date: Date = Date()) -> String {
        let id = ids.next("cv")
        dm.conversations.append(MockConversation(id: id, kind: kind, title: title, participants: participants, createdAt: date))
        return id
    }

    @discardableResult
    func addDM(_ conversationID: String, from sender: String, _ body: String, replyTo: String? = nil, at date: Date = Date()) -> String {
        let id = ids.next("dm")
        dm.messages.append(MockDM(id: id, conversationID: conversationID, senderID: sender, replyToID: replyTo, body: body, createdAt: date))
        // Sending moves my own read marker forward.
        if let index = conversationIndex(conversationID) { dm.conversations[index].readMarkers[sender] = id }
        return id
    }

    // MARK: - Lookups

    func conversationIndex(_ id: String) -> Int? { dm.conversations.firstIndex { $0.id == id } }
    func dmIndex(_ id: String) -> Int? { dm.messages.firstIndex { $0.id == id } }

    /// The direct (one-to-one) conversation between two people, if any.
    func directConversation(_ a: String, _ b: String) -> MockConversation? {
        dms.conversations.first { $0.kind == "direct" && Set($0.participants) == Set([a, b]) }
    }

    /// Messages in a conversation the viewer can see (not in their trash), oldest first.
    func visibleDMs(in conversationID: String, viewer: String) -> [MockDM] {
        dm.messages.filter { $0.conversationID == conversationID && $0.trashedAt[viewer] == nil }
    }

    func unreadDMs(_ conversation: MockConversation, viewer: String) -> Int {
        let marker = conversation.readMarkers[viewer] ?? ""
        return visibleDMs(in: conversation.id, viewer: viewer).filter { $0.senderID != viewer && !$0.unsent && $0.id > marker }.count
    }

    func isMuted(_ conversation: MockConversation, viewer: String) -> Bool {
        (conversation.mutedUntil[viewer] ?? .distantPast) > Date()
    }

    /// `GET /v1/dm/eligibility`: the recipient's *Who can message you* setting, and blocks.
    func dmEligibility(from me: String, to other: String) -> (allowed: Bool, reason: String?) {
        _ = dms // the seed sets Linus's policy
        guard let user = users[other], other != me, !user.needsHandle else { return (false, "not_available") }
        if blocks.contains("\(me)>\(other)") || blocks.contains("\(other)>\(me)") { return (false, "not_available") }
        switch appSettings(other)["dm_policy"]?.stringValue ?? "mutuals" {
        case "anyone": return (true, nil)
        case "following": return isFollowing(other, me) ? (true, nil) : (false, "recipient_follows_only")
        default: return isFollowing(other, me) && isFollowing(me, other) ? (true, nil) : (false, "mutuals_only")
        }
    }

    // MARK: - JSON (DmConversation, DmMessage, DmTrashedMessage, DmUser)

    func dmUserJSON(_ id: String) -> [String: JSONValue] {
        let user = users[id]
        return [
            "id": .string(id), "handle": .optional(user?.handle), "display_name": .optional(user?.displayName),
            "avatar_url": nil, "inactive": .bool(user == nil),
        ]
    }

    func conversationJSON(_ conversation: MockConversation, viewer: String) -> JSONValue {
        let visible = visibleDMs(in: conversation.id, viewer: viewer)
        let last = visible.last
        let participants: [JSONValue] = conversation.participants.map { id in
            var json = dmUserJSON(id)
            json["left"] = .bool(conversation.left.contains(id))
            json["last_read_message_id"] = .optional(conversation.readMarkers[id])
            return .object(json)
        }
        let lastMessage: JSONValue = last.map { message in
            [
                "id": .string(message.id), "sender_id": .string(message.senderID),
                "excerpt": .string(message.unsent ? "" : String(message.body.prefix(100))),
                "media_count": 0, "created_at": iso(message.createdAt),
            ]
        } ?? .null
        return [
            "id": .string(conversation.id), "kind": .string(conversation.kind), "title": .optional(conversation.title),
            "participants": .array(participants),
            "others": .array(conversation.participants.filter { $0 != viewer }.map(JSONValue.string)),
            "last_message": lastMessage, "last_message_at": iso(last?.createdAt),
            "unread": .number(Double(unreadDMs(conversation, viewer: viewer))),
            "muted_until": iso(conversation.mutedUntil[viewer].flatMap { $0 > Date() ? $0 : nil }),
            "left": .bool(conversation.left.contains(viewer)), "created_at": iso(conversation.createdAt),
        ]
    }

    func dmJSON(_ message: MockDM, viewer: String) -> JSONValue {
        .object(dmFields(message, viewer: viewer))
    }

    private func dmFields(_ message: MockDM, viewer: String) -> [String: JSONValue] {
        [
            "id": .string(message.id), "conversation_id": .string(message.conversationID),
            "sender_id": .string(message.senderID), "reply_to_id": .optional(message.replyToID),
            "body": .string(message.unsent ? "" : message.body), "deleted": .bool(message.unsent),
            "media": .array(message.unsent ? [] : message.media.map { id in
                ["id": .string(id), "kind": "image", "alt_text": nil, "url": .string("https://mock-media.invalid/\(id)"),
                 "preview_url": .string("https://mock-media.invalid/\(id)/preview"), "width": nil, "height": nil]
            }),
            "link_cards": [],
            "reactions": .array(message.reactions.filter { !$0.users.isEmpty }.map { reaction in
                ["emoji": .string(reaction.emoji), "count": .number(Double(reaction.users.count)),
                 "mine": .bool(reaction.users.contains(viewer))]
            }),
            "edited_at": iso(message.editedAt), "created_at": iso(message.createdAt),
        ]
    }

    func trashedDMJSON(_ message: MockDM, viewer: String) -> JSONValue {
        var json = dmFields(message, viewer: viewer)
        json["deleted_at"] = iso(message.trashedAt[viewer])
        if let conversation = dm.conversations.first(where: { $0.id == message.conversationID }) {
            json["conversation"] = [
                "id": .string(conversation.id), "kind": .string(conversation.kind), "title": .optional(conversation.title),
                "participants": .array(conversation.participants.map { id in
                    var person = dmUserJSON(id)
                    person["left"] = .bool(conversation.left.contains(id))
                    return .object(person)
                }),
            ]
        }
        return .object(json)
    }
}
