import Foundation
import ILCore

extension MockInterlinedList {
    /// Routes for this feature area; return nil for operations it doesn't handle. Runs under `state.lock`.
    func handleDirectMessages(_ call: MockCall, me: String) -> MockReply? {
        switch call.operationID {
        case "getDmConversations": return dmConversations(call, me: me)
        case "postDmConversations": return startConversation(call, me: me)
        case "getDmConversationsId": return withConversation(call, me: me) { .ok(state.conversationJSON($0, viewer: me)) }
        case "patchDmConversationsId": return patchConversation(call, me: me)
        case "postDmConversationsIdLeave": return leaveConversation(call, me: me)
        case "getDmConversationsIdMessages": return dmMessages(call, me: me)
        case "postDmConversationsIdMessages": return sendDM(call, me: me)
        case "postDmConversationsIdRead": return markDMRead(call, me: me)
        case "postDmConversationsIdReport": return reportConversation(call, me: me)
        case "getDmEligibilityUserId": return dmEligibility(call, me: me)
        case "getDmMessagesDeleted": return trashedDMs(call, me: me)
        case "patchDmMessagesId": return editDM(call, me: me)
        case "deleteDmMessagesId": return deleteDM(call, me: me)
        case "putDmMessagesIdReactionsEmoji": return reactDM(call, me: me, on: true)
        case "deleteDmMessagesIdReactionsEmoji": return reactDM(call, me: me, on: false)
        case "postDmMessagesIdRestore": return restoreDM(call, me: me)
        case "getDmRecipients": return dmRecipients(call, me: me)
        case "getDmUnreadCount": return dmUnreadCount(me: me)
        default: return nil
        }
    }

    // MARK: - Test hooks

    /// Simulates `sender` messaging `recipient` (handles or IDs) in their one-to-one conversation,
    /// creating it if needed, with the realtime hints the server sends. Returns the message ID.
    @discardableResult
    public func simulateDirectMessage(from sender: String, to recipient: String, text: String) -> String? {
        let sent: (conversation: String, message: String, sender: String)? = state.lock.withLock {
            guard let from = state.user(handleOrID: sender)?.id, let to = state.user(handleOrID: recipient)?.id else { return nil }
            let conversation = state.directConversation(from, to)?.id
                ?? state.openConversation(kind: "direct", title: nil, participants: [from, to])
            return (conversation, state.addDM(conversation, from: from, text), from)
        }
        guard let sent else { return nil }
        realtime.emit(channel: "dm/\(sent.conversation)", type: "dm.message.created",
                      data: ["id": .string(sent.message), "conversation_id": .string(sent.conversation), "sender_id": .string(sent.sender)])
        realtime.emit(channel: "user", type: "dm.unread_count", data: ["conversation_id": .string(sent.conversation)])
        return sent.message
    }

    /// Simulates `sender` typing in their one-to-one conversation with `recipient`.
    public func simulateDirectMessageTyping(from sender: String, to recipient: String) {
        let found: (conversation: String, user: MockUser)? = state.lock.withLock {
            guard let from = state.user(handleOrID: sender), let to = state.user(handleOrID: recipient)?.id,
                  let conversation = state.directConversation(from.id, to) else { return nil }
            return (conversation.id, from)
        }
        guard let found else { return }
        realtime.emit(channel: "dm/\(found.conversation)/typing", type: "dm.typing", data: [
            "user_id": .string(found.user.id), "usr": .string("usr_\(found.user.id.dropFirst(2))"), "handle": .string(found.user.handle),
        ])
    }

    /// Simulates `reader` reading everything in their one-to-one conversation with `other` (**Seen**).
    public func simulateDirectMessageRead(by reader: String, with other: String) {
        let read: (conversation: String, user: String, message: String)? = state.lock.withLock {
            guard let readerID = state.user(handleOrID: reader)?.id, let otherID = state.user(handleOrID: other)?.id,
                  let conversation = state.directConversation(readerID, otherID), let index = state.conversationIndex(conversation.id),
                  let last = state.visibleDMs(in: conversation.id, viewer: readerID).last else { return nil }
            state.dm.conversations[index].readMarkers[readerID] = last.id
            return (conversation.id, readerID, last.id)
        }
        guard let read else { return }
        realtime.emit(channel: "dm/\(read.conversation)", type: "dm.read",
                      data: ["user_id": .string(read.user), "last_read_message_id": .string(read.message)])
    }

    // MARK: - Conversations

    private func conversationEvents(_ id: String) -> String { "dm/\(id)" }

    private func withConversation(_ call: MockCall, me: String, _ work: (MockConversation) -> MockReply) -> MockReply {
        guard let id = call.segment(after: "conversations"), let index = state.conversationIndex(id),
              state.dms.conversations[index].isParticipant(me) else { return .notFound }
        return work(state.dm.conversations[index])
    }

    private func dmConversations(_ call: MockCall, me: String) -> MockReply {
        let trash = call.query["folder"] == "trash"
        let items = state.dms.conversations
            .filter { $0.isParticipant(me) && $0.left.contains(me) == trash }
            .sorted { lastActivity($0, me) > lastActivity($1, me) }
            .map { state.conversationJSON($0, viewer: me) }
        return .ok(state.page(items, cursor: call.query["cursor"], limit: min(call.int("limit") ?? 25, 100)))
    }

    private func lastActivity(_ conversation: MockConversation, _ me: String) -> Date {
        state.visibleDMs(in: conversation.id, viewer: me).last?.createdAt ?? conversation.createdAt
    }

    private func startConversation(_ call: MockCall, me: String) -> MockReply {
        guard state.users[me]?.emailVerified == true else {
            return .error(403, "email_unverified", "Verify your email address before sending messages.")
        }
        var others: [String] = []
        for id in call.body?["participant_ids"]?.arrayValue?.compactMap(\.stringValue) ?? [] where id != me && !others.contains(id) {
            others.append(id)
        }
        guard !others.isEmpty else { return .error(422, "validation_failed", "Choose someone to message.") }
        guard others.count < 32 else { return .error(422, "validation_failed", "A group can have up to 32 people.") }
        let refused = others.enumerated().compactMap { offset, id -> JSONValue? in
            let check = state.dmEligibility(from: me, to: id)
            guard !check.allowed else { return nil }
            return ["field": .string("participant_ids[\(offset)]"), "code": .optional(check.reason),
                    "message": .string(DMEligibility(allowed: false, reason: check.reason).explanation ?? "")]
        }
        if !refused.isEmpty {
            return MockReply(status: 403, body: ["error": [
                "code": "dm_not_allowed",
                "message": .string(refused.count == 1 && others.count == 1
                    ? (refused[0]["message"]?.stringValue ?? "You can't message this person.")
                    : "You can't message some of these people."),
                "details": ["fields": .array(refused)],
            ]])
        }
        if others.count == 1, let existing = state.directConversation(me, others[0]), let index = state.conversationIndex(existing.id) {
            state.dm.conversations[index].left.remove(me) // rejoin if I had left it
            return .ok(state.conversationJSON(state.dm.conversations[index], viewer: me))
        }
        let title = call.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = state.openConversation(kind: others.count == 1 ? "direct" : "group",
                                        title: others.count == 1 || title?.isEmpty != false ? nil : String(title!.prefix(100)),
                                        participants: [me] + others)
        guard let index = state.conversationIndex(id) else { return .notFound }
        return .created(state.conversationJSON(state.dm.conversations[index], viewer: me))
    }

    private func patchConversation(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "conversations"), let index = state.conversationIndex(id),
              state.dms.conversations[index].isActive(me) else { return .notFound }
        if let title = call.body?["title"] {
            guard state.dm.conversations[index].kind == "group" else {
                return .error(422, "groups_only", "Only group conversations have a name.")
            }
            let trimmed = title.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            state.dm.conversations[index].title = trimmed?.isEmpty == false ? String(trimmed!.prefix(100)) : nil
        }
        if let mute = call.body?["mute"]?.boolValue {
            state.dm.conversations[index].mutedUntil[me] = mute ? MockDMStore.mutedForever : nil
        }
        if let until = call.body?["muted_until"] {
            state.dm.conversations[index].mutedUntil[me] = ISO8601.date(until.stringValue)
        }
        return .ok(state.conversationJSON(state.dm.conversations[index], viewer: me))
    }

    private func leaveConversation(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "conversations"), let index = state.conversationIndex(id),
              state.dms.conversations[index].isParticipant(me) else { return .notFound }
        state.dm.conversations[index].left.insert(me)
        return .noContent
    }

    private func reportConversation(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "conversations"), let index = state.conversationIndex(id),
              state.dms.conversations[index].isParticipant(me) else { return .notFound }
        let reasons = ["spam", "harassment", "misinformation", "inappropriate", "illegal", "other"]
        guard let reason = call.string("reason"), reasons.contains(reason) else {
            return .error(422, "validation_failed", "Choose a reason.")
        }
        state.dm.conversations[index].reports.append((me, reason, call.string("detail")))
        return .created(["report_id": .string(state.ids.next("rp")), "status": "open"])
    }

    // MARK: - Messages

    private func dmMessages(_ call: MockCall, me: String) -> MockReply {
        withConversation(call, me: me) { conversation in
            let all = state.visibleDMs(in: conversation.id, viewer: me)
            let limit = max(1, min(call.int("limit") ?? 50, 100))
            if let after = call.query["after"] {
                let newer = all.filter { $0.id > after }
                let slice = Array(newer.prefix(limit))
                let more = newer.count > slice.count
                return .ok(["data": .array(slice.map { state.dmJSON($0, viewer: me) }),
                            "page": ["next_cursor": more ? .optional(slice.last?.id) : nil, "has_more": .bool(more)]])
            }
            let older = call.query["cursor"].map { cursor in all.filter { $0.id < cursor } } ?? all
            let slice = Array(older.reversed().prefix(limit))
            let more = older.count > slice.count
            // `next_cursor` is the oldest message ID returned.
            return .ok(["data": .array(slice.map { state.dmJSON($0, viewer: me) }),
                        "page": ["next_cursor": more ? .optional(slice.last?.id) : nil, "has_more": .bool(more)]])
        }
    }

    private func sendDM(_ call: MockCall, me: String) -> MockReply {
        guard state.users[me]?.emailVerified == true else {
            return .error(403, "email_unverified", "Verify your email address before sending messages.")
        }
        return withConversation(call, me: me) { conversation in
            guard conversation.isActive(me) else { return .error(403, "forbidden", "You left this conversation.") }
            let body = call.string("body") ?? ""
            let media = call.body?["media_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !media.isEmpty else {
                return .error(422, "validation_failed", "Write something first.")
            }
            guard media.count <= 8 else { return .error(422, "validation_failed", "Attach up to 8 images.") }
            guard body.count <= 10_000 else { return .error(422, "validation_failed", "Messages can be up to 10,000 characters.") }
            let replyTo = call.string("reply_to_id")
            if let replyTo, !state.dm.messages.contains(where: { $0.id == replyTo && $0.conversationID == conversation.id }) {
                return .error(422, "validation_failed", "That message isn't in this conversation.")
            }
            let id = state.addDM(conversation.id, from: me, body, replyTo: replyTo)
            guard let index = state.dmIndex(id) else { return .notFound }
            state.dm.messages[index].media = media
            return .created(state.dmJSON(state.dm.messages[index], viewer: me))
                .with(event: "dm.message.created", on: conversationEvents(conversation.id),
                      data: ["id": .string(id), "conversation_id": .string(conversation.id), "sender_id": .string(me)])
        }
    }

    private func markDMRead(_ call: MockCall, me: String) -> MockReply {
        withConversation(call, me: me) { conversation in
            guard let messageID = call.string("last_read_message_id"),
                  state.dm.messages.contains(where: { $0.id == messageID && $0.conversationID == conversation.id }),
                  let index = state.conversationIndex(conversation.id) else {
                return .error(422, "validation_failed", "That message isn't in this conversation.")
            }
            // The marker only moves forward.
            let current = conversation.readMarkers[me] ?? ""
            guard messageID > current else { return .noContent }
            state.dm.conversations[index].readMarkers[me] = messageID
            return .noContent
                .with(event: "dm.read", on: conversationEvents(conversation.id),
                      data: ["user_id": .string(me), "last_read_message_id": .string(messageID)])
                .with(event: "dm.unread_count", on: "user", data: [:])
        }
    }

    /// Finds a message in a conversation I'm part of.
    private func withDM(_ call: MockCall, me: String, _ work: (Int, MockConversation) -> MockReply) -> MockReply {
        guard let id = call.segment(after: "messages"), let index = state.dmIndex(id),
              let conversation = state.dms.conversations.first(where: { $0.id == state.dm.messages[index].conversationID }),
              conversation.isParticipant(me) else { return .notFound }
        return work(index, conversation)
    }

    private func editDM(_ call: MockCall, me: String) -> MockReply {
        withDM(call, me: me) { index, conversation in
            let message = state.dm.messages[index]
            guard message.senderID == me, !message.unsent else { return .error(403, "forbidden", "Only the sender can edit this.") }
            guard Date().timeIntervalSince(message.createdAt) <= MockDMStore.editWindow else {
                return .error(409, "edit_window_closed", "Messages can only be edited for 15 minutes after sending.")
            }
            let body = call.string("body") ?? ""
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, body.count <= 10_000 else {
                return .error(422, "validation_failed", "Write something first.")
            }
            state.dm.messages[index].body = body
            state.dm.messages[index].editedAt = Date()
            return .ok(state.dmJSON(state.dm.messages[index], viewer: me))
                .with(event: "dm.message.updated", on: conversationEvents(conversation.id), data: ["id": .string(message.id)])
        }
    }

    private func deleteDM(_ call: MockCall, me: String) -> MockReply {
        withDM(call, me: me) { index, conversation in
            let message = state.dm.messages[index]
            if call.query["for"] == "everyone" {
                guard message.senderID == me else { return .error(403, "forbidden", "Only the sender can unsend this.") }
                guard Date().timeIntervalSince(message.createdAt) <= MockDMStore.editWindow else {
                    return .error(409, "edit_window_closed", "Messages can only be unsent for 15 minutes after sending.")
                }
                state.dm.messages[index].unsent = true
                return MockReply.noContent
                    .with(event: "dm.message.deleted", on: conversationEvents(conversation.id), data: ["id": .string(message.id)])
            }
            state.dm.messages[index].trashedAt[me] = Date()
            return .noContent
        }
    }

    private func restoreDM(_ call: MockCall, me: String) -> MockReply {
        withDM(call, me: me) { index, _ in
            guard state.dm.messages[index].trashedAt[me] != nil else { return .notFound }
            state.dm.messages[index].trashedAt[me] = nil
            return .ok(state.dmJSON(state.dm.messages[index], viewer: me))
        }
    }

    private func trashedDMs(_ call: MockCall, me: String) -> MockReply {
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        let items = state.dms.messages
            .filter { ($0.trashedAt[me] ?? .distantPast) > cutoff }
            .sorted { ($0.trashedAt[me] ?? .distantPast) > ($1.trashedAt[me] ?? .distantPast) }
            .map { state.trashedDMJSON($0, viewer: me) }
        return .ok(state.page(items, cursor: call.query["cursor"], limit: min(call.int("limit") ?? 50, 100)))
    }

    private func reactDM(_ call: MockCall, me: String, on: Bool) -> MockReply {
        withDM(call, me: me) { index, conversation in
            guard let emoji = call.segment(after: "reactions"), !emoji.isEmpty, emoji.count <= 8 else {
                return .error(422, "validation_failed", "Choose an emoji.")
            }
            var reactions = state.dm.messages[index].reactions
            if let existing = reactions.firstIndex(where: { $0.emoji == emoji }) {
                reactions[existing].users.removeAll { $0 == me }
                if on { reactions[existing].users.append(me) }
            } else if on {
                reactions.append(MockDM.Reaction(emoji: emoji, users: [me]))
            }
            state.dm.messages[index].reactions = reactions.filter { !$0.users.isEmpty }
            let id = state.dm.messages[index].id
            return .ok(state.dmJSON(state.dm.messages[index], viewer: me))
                .with(event: "dm.reaction", on: conversationEvents(conversation.id),
                      data: ["id": .string(id), "emoji": .string(emoji), "user_id": .string(me), "added": .bool(on)])
        }
    }

    // MARK: - People and counts

    private func dmRecipients(_ call: MockCall, me: String) -> MockReply {
        let query = (call.query["q"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        let handleQuery = query.hasPrefix("@") ? String(query.dropFirst()) : query
        let matches = state.users.values
            .filter { $0.id != me && !$0.handle.isEmpty && state.dmEligibility(from: me, to: $0.id).allowed }
            .filter { query.isEmpty || $0.handle.lowercased().hasPrefix(handleQuery) || $0.displayName.lowercased().contains(query) }
            .sorted { $0.displayName < $1.displayName }
            .prefix(20)
            .map { JSONValue.object(state.dmUserJSON($0.id)) }
        return .ok(["data": .array(Array(matches))])
    }

    private func dmEligibility(_ call: MockCall, me: String) -> MockReply {
        guard let id = call.segment(after: "eligibility"), state.users[id] != nil else { return .notFound }
        let check = state.dmEligibility(from: me, to: id)
        var json: [String: JSONValue] = ["allowed": .bool(check.allowed)]
        if let reason = check.reason { json["reason"] = .string(reason) }
        return .ok(.object(json))
    }

    private func dmUnreadCount(me: String) -> MockReply {
        let counts = state.dms.conversations
            .filter { $0.isActive(me) && !state.isMuted($0, viewer: me) }
            .map { state.unreadDMs($0, viewer: me) }
        return .ok(["unread": .number(Double(counts.reduce(0, +))), "conversations": .number(Double(counts.filter { $0 > 0 }.count))])
    }
}
