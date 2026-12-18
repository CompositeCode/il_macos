import Foundation
import ILMock
import Testing
@testable import ILCore

/// Phase 2 direct-message flows through the real service, generated client and middlewares
/// against the mock API. Every response decodes with the generated types, which is how the mock
/// is checked against the contract (SPECIFICATION.md 9, 18).
@MainActor
struct DirectMessagesFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    func direct(_ session: Session, with handle: String) async throws -> DMConversation {
        let inbox = try await session.directMessages.conversations(.inbox)
        return try #require(inbox.items.first { !$0.isGroup && $0.otherParticipants.contains { $0.handle == handle } })
    }

    func userID(_ session: Session, _ handle: String) async throws -> String {
        try await session.people.profile(handle).id
    }

    @Test func inboxListsSeededConversationsNewestFirst() async throws {
        let session = try await signedIn()
        let inbox = try await session.directMessages.conversations(.inbox)
        #expect(inbox.items.count == 2)
        let first = try #require(inbox.items.first)
        #expect(!first.isGroup, "the one-to-one with Grace has the newest activity")
        #expect(first.displayTitle == "Grace Hopper")
        #expect(first.unread == 1)
        #expect(first.lastMessage?.excerpt == "Let me know what you think of section two.")
        let group = try #require(inbox.items.last)
        #expect(group.isGroup && group.displayTitle == "Science Club")
        #expect(group.participants.count == 3 && group.others.count == 2)
        #expect(try await session.directMessages.conversations(.trash).items.isEmpty)

        let unread = try await session.directMessages.unreadCount()
        #expect(unread.unread == 1 && unread.conversations == 1)
    }

    @Test func messagesPageNewestFirstWithOlderCursorAndAfter() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        let newest = try await session.directMessages.messages(in: conversation.id, limit: 2)
        #expect(newest.items.map(\.body) == ["Let me know what you think of section two.", "Yes, reading them tonight."])
        #expect(newest.hasMore)
        let older = try await session.directMessages.messages(in: conversation.id, cursor: newest.nextCursor, limit: 2)
        #expect(older.items.map(\.body) == ["Did you get my notes on the compiler?"])
        #expect(!older.hasMore)
        let after = try await session.directMessages.messages(in: conversation.id, after: older.items[0].id)
        #expect(after.items.map(\.body) == ["Yes, reading them tonight.", "Let me know what you think of section two."], "oldest first")
    }

    @Test func startOneToOneIsDeduplicated() async throws {
        let session = try await signedIn()
        let grace = try await userID(session, "grace")
        let existing = try await direct(session, with: "grace")
        let started = try await session.directMessages.start(with: [grace])
        #expect(started.existing)
        #expect(started.conversation.id == existing.id)
        #expect(try await session.directMessages.conversations().items.count == 2)
    }

    @Test func startGroupWithNameAndSend() async throws {
        let session = try await signedIn()
        let grace = try await userID(session, "grace")
        let linus = try await userID(session, "linus")
        let started = try await session.directMessages.start(with: [grace, linus], title: "  Lab notes  ")
        #expect(!started.existing)
        #expect(started.conversation.isGroup)
        #expect(started.conversation.title == "Lab notes")
        #expect(started.conversation.participants.count == 3)

        let again = try await session.directMessages.start(with: [grace, linus])
        #expect(!again.existing, "groups aren't de-duplicated")
        #expect(again.conversation.displayTitle == "Grace Hopper, Linus Pauling")
    }

    @Test func eligibilityAndRefusal() async throws {
        let session = try await signedIn()
        let grace = try await userID(session, "grace")
        let hedy = try await userID(session, "hedy")
        #expect(try await session.directMessages.eligibility(grace).allowed, "Ada and Grace follow each other")
        let refused = try await session.directMessages.eligibility(hedy)
        #expect(!refused.allowed)
        #expect(refused.reason == "mutuals_only")
        #expect(refused.explanation != nil)

        do {
            _ = try await session.directMessages.start(with: [hedy])
            Issue.record("expected dm_not_allowed")
        } catch let error as ILError {
            #expect(error.code == "dm_not_allowed")
            #expect(error.status == 403)
        }

        let recipients = try await session.directMessages.recipients(matching: "")
        #expect(Set(recipients.compactMap(\.handle)) == ["grace", "linus"], "only people Ada can message")
        #expect(try await session.directMessages.recipients(matching: "lin").map(\.handle) == ["linus"])
        #expect(try await session.directMessages.recipients(matching: "hedy").isEmpty)
    }

    @Test func sendEditAndEditWindow() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        let page = try await session.directMessages.messages(in: conversation.id)
        let graceLast = try #require(page.items.first)

        var request = DMSendRequest(body: "Section two is **excellent**.", replyToID: graceLast.id)
        let sent = try await session.directMessages.send(request, in: conversation.id)
        #expect(sent.replyToID == graceLast.id)
        #expect(sent.senderID == session.me.id)
        #expect(sent.editTimeRemaining(me: session.me.id) != nil)

        // Retrying the same action reuses its idempotency key.
        request.body = "Section two is excellent."
        let edited = try await session.directMessages.edit(sent.id, body: request.body)
        #expect(edited.body == "Section two is excellent.")
        #expect(edited.isEdited)

        let old = try #require(page.items.first { $0.senderID == session.me.id })
        #expect(old.editTimeRemaining(me: session.me.id) == nil, "seeded messages are hours old")
        do {
            _ = try await session.directMessages.edit(old.id, body: "Too late")
            Issue.record("expected edit_window_closed")
        } catch let error as ILError {
            #expect(error.code == "edit_window_closed")
        }
        await #expect(throws: ILError.self, "only the sender edits") {
            _ = try await session.directMessages.edit(graceLast.id, body: "Not mine")
        }

        let newest = try await session.directMessages.messages(in: conversation.id, limit: 1)
        #expect(newest.items.first?.id == sent.id)
        #expect(try await session.directMessages.conversations().items.first?.lastMessage?.id == sent.id)
    }

    @Test func deleteForMeThenRestore() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        let target = try #require(try await session.directMessages.messages(in: conversation.id).items.first)

        try await session.directMessages.deleteForMe(target.id)
        #expect(!(try await session.directMessages.messages(in: conversation.id).items.contains { $0.id == target.id }))
        let trash = try await session.directMessages.trashedMessages()
        let trashed = try #require(trash.items.first)
        #expect(trashed.id == target.id)
        #expect(trashed.deletedAt != nil)
        #expect(trashed.conversationTitle(me: session.me.id) == "Grace Hopper")

        // Only my copy moved: the conversation preview for Grace's side is unaffected, and mine
        // now ends at the previous message.
        #expect(try await session.directMessages.conversation(conversation.id).lastMessage?.id != target.id)
        let restored = try await session.directMessages.restore(target.id)
        #expect(restored.id == target.id)
        #expect(try await session.directMessages.trashedMessages().items.isEmpty)
        #expect(try await session.directMessages.messages(in: conversation.id).items.contains { $0.id == target.id })
    }

    @Test func reactionsToggle() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        let target = try #require(try await session.directMessages.messages(in: conversation.id).items.first)

        let reacted = try await session.directMessages.setReaction("👍", on: target.id, true)
        #expect(reacted.reactions == [DMMessage.Reaction(emoji: "👍", count: 1, mine: true)])
        let again = try await session.directMessages.setReaction("👍", on: target.id, true)
        #expect(again.reactions.first?.count == 1, "reacting twice is idempotent")
        let removed = try await session.directMessages.setReaction("👍", on: target.id, false)
        #expect(removed.reactions.isEmpty)

        var local = target
        local.toggleReaction("🎉")
        #expect(local.reactions.first?.mine == true)
        local.toggleReaction("🎉")
        #expect(local.reactions.isEmpty)
    }

    @Test func markReadAndSeen() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        let newest = try #require(try await session.directMessages.messages(in: conversation.id).items.first)
        try await session.directMessages.markRead(conversation.id, upTo: newest.id)
        let read = try await session.directMessages.conversation(conversation.id)
        #expect(read.unread == 0)
        #expect(try await session.directMessages.unreadCount().unread == 0)

        // Seen: Grace has read Ada's reply in the one-to-one; Linus hasn't in the group.
        let adaReply = try #require(try await session.directMessages.messages(in: conversation.id).items.first { $0.senderID == session.me.id })
        #expect(read.isSeen(adaReply.id))
        let group = try #require(try await session.directMessages.conversations().items.first { $0.isGroup })
        let adaGroup = try #require(try await session.directMessages.messages(in: group.id).items.first { $0.senderID == session.me.id })
        #expect(!group.isSeen(adaGroup.id))

        var live = group
        let linus = try await userID(session, "linus")
        live.applyRead(userID: linus, lastReadMessageID: adaGroup.id)
        #expect(live.isSeen(adaGroup.id), "dm.read moves Linus's marker")
        live.applyRead(userID: linus, lastReadMessageID: "dm_0")
        #expect(live.isSeen(adaGroup.id), "markers never move back")
    }

    @Test func renameGroupMuteAndLeave() async throws {
        let session = try await signedIn()
        let inbox = try await session.directMessages.conversations()
        let group = try #require(inbox.items.first { $0.isGroup })
        let direct = try #require(inbox.items.first { !$0.isGroup })

        let renamed = try await session.directMessages.rename(group.id, title: "Chemistry Club")
        #expect(renamed.displayTitle == "Chemistry Club")
        do {
            _ = try await session.directMessages.rename(direct.id, title: "Nope")
            Issue.record("expected groups_only")
        } catch let error as ILError {
            #expect(error.code == "groups_only")
        }

        let muted = try await session.directMessages.setMuted(direct.id, true)
        #expect(muted.isMuted())
        #expect(try await session.directMessages.unreadCount().unread == 0, "muted conversations don't count")
        let unmuted = try await session.directMessages.setMuted(direct.id, false)
        #expect(!unmuted.isMuted())
        #expect(try await session.directMessages.unreadCount().unread == 1)

        try await session.directMessages.leave(group.id)
        #expect(try await session.directMessages.conversations().items.map(\.id) == [direct.id])
        let trash = try await session.directMessages.conversations(.trash)
        #expect(trash.items.map(\.id) == [group.id])
        #expect(trash.items.first?.left == true)
    }

    @Test func leavingADirectConversationAndStartingAgainRejoins() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        try await session.directMessages.leave(conversation.id)
        let grace = try await userID(session, "grace")
        let started = try await session.directMessages.start(with: [grace])
        #expect(started.existing && started.conversation.id == conversation.id)
        #expect(!started.conversation.left)
    }

    @Test func reportWithTheFiveDMReasons() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        #expect(DMReportReason.allCases.map(\.title) == ["Spam", "Harassment or bullying", "Hateful conduct", "Illegal content", "Something else"])
        for reason in DMReportReason.allCases {
            try await session.directMessages.report(conversation.id, reason: reason, detail: reason == .other ? "Details" : nil)
        }
    }

    @Test func realtimeMessageCreatedHintAndCatchUp() async throws {
        let session = try await signedIn()
        let conversation = try await direct(session, with: "grace")
        let newestBefore = try #require(try await session.directMessages.messages(in: conversation.id, limit: 1).items.first)

        var received: [RealtimeEvent] = []
        session.hub.listen("dm.") { received.append($0) }
        session.requestChannels(["dm/\(conversation.id)"], for: "test")
        try await Task.sleep(for: .milliseconds(50))

        let sentID = try #require(mock.simulateDirectMessage(from: "grace", to: "ada", text: "Are you there?"))
        #expect(await eventually { received.contains { $0.type == "dm.message.created" } && received.contains { $0.type == "dm.unread_count" } })
        let hint = try #require(received.first { $0.type == "dm.message.created" })
        #expect(hint.channel == "dm/\(conversation.id)")
        #expect(hint.data?["conversation_id"]?.stringValue == conversation.id)
        #expect(received.contains { $0.type == "dm.unread_count" })

        // Events are hints: fetch what's new with ?after=.
        let caughtUp = try await session.directMessages.messages(in: conversation.id, after: newestBefore.id)
        #expect(caughtUp.items.map(\.id) == [sentID])
        #expect(try await session.directMessages.unreadCount().unread == 2)

        mock.simulateDirectMessageTyping(from: "grace", to: "ada")
        #expect(await eventually { received.contains { $0.type == "dm.typing" } })
        let typing = try #require(received.first { $0.type == "dm.typing" })
        #expect(typing.channel == "dm/\(conversation.id)/typing")
        #expect(typing.data?["handle"]?.stringValue == "grace")
        session.releaseChannels(for: "test")
    }

    @Test func typingPublishesAreThrottled() async throws {
        let session = try await signedIn()
        var throttle = TypingThrottle()
        let start = Date()
        let results = [0, 1, 2.9, 3].map { throttle.shouldPublish(at: start.addingTimeInterval($0)) }
        #expect(results == [true, false, false, true])

        let conversation = try await direct(session, with: "grace")
        await session.publishTyping(in: conversation.id)
        #expect(mock.realtime.published.contains { $0.channel == "dm/\(conversation.id)/typing" && $0.type == "dm.typing" })
    }
}
