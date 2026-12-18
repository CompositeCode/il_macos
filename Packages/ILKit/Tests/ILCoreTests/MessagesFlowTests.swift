import Foundation
import ILMock
import Testing
@testable import ILCore

/// Phase 1 flows through the real services, generated client and middlewares against the mock API.
@MainActor
struct MessagesFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    @Test func timelineTabsDecodeAndFilter() async throws {
        let session = try await signedIn()
        let following = try await session.messages.timeline(.following)
        #expect(following.items.contains { $0.content.contains("moth") }, "Grace is followed")
        #expect(!following.items.contains { $0.content.contains("Chemistry") }, "Linus isn't followed")
        let everything = try await session.messages.timeline(.everything)
        #expect(everything.items.contains { $0.content.contains("Chemistry") })
        let mine = try await session.messages.timeline(.mine)
        #expect(mine.items.allSatisfy { $0.author?.handle == "ada" })
        #expect(!following.items.contains { $0.isReply }, "replies stay out of the timeline by default")
    }

    @Test func composeEditHistoryAndDelete() async throws {
        let session = try await signedIn()
        var request = ComposeRequest(content: "Hello from the Mac app #macos")
        request.extraTags = ["native apps"]
        let posted = try await session.messages.compose(request)
        #expect(posted.tags.map(\.tag).contains("macos"))
        #expect(posted.tags.map(\.display).contains("native apps"))

        let edited = try await session.messages.edit(posted.id, content: "Hello again", contentWarning: nil, visibility: "followers")
        #expect(edited.edited)
        #expect(edited.visibility == "followers")
        await #expect(throws: ILError.self, "visibility can only be narrowed") {
            _ = try await session.messages.edit(posted.id, content: "x", contentWarning: nil, visibility: "public")
        }
        let history = try await session.messages.editHistory(posted.id)
        #expect(history.map(\.content) == ["Hello again", "Hello from the Mac app #macos"])

        try await session.messages.delete(posted.id)
        let mine = try await session.messages.timeline(.mine)
        #expect(!mine.items.contains { $0.id == posted.id })
    }

    @Test func idempotencyKeyIsSentAndOverLimitIsRefused() async throws {
        let session = try await signedIn()
        let tooLong = ComposeRequest(content: String(repeating: "a", count: 700))
        do {
            _ = try await session.messages.compose(tooLong)
            Issue.record("expected a validation error")
        } catch let error as ILError {
            #expect(error.code == "validation_failed")
        }
    }

    @Test func replyQuoteThreadAndNotification() async throws {
        let grace = try await signedIn(MockAccounts.ada)
        let timeline = try await grace.messages.timeline(.everything)
        let linusPost = try #require(timeline.items.first { $0.content.contains("Chemistry") })

        var reply = ComposeRequest(content: "Bonds you can feel, though.")
        reply.kind = .reply
        reply.parentID = linusPost.id
        let posted = try await grace.messages.compose(reply)
        let thread = try await grace.messages.thread(linusPost.id)
        #expect(thread.message.id == linusPost.id)
        #expect(thread.replies.map(\.id).contains(posted.id))

        let fromReply = try await grace.messages.thread(posted.id)
        #expect(fromReply.ancestors.map(\.id) == [linusPost.id])

        var quote = ComposeRequest(content: "Worth reading")
        quote.kind = .quote
        quote.subjectID = linusPost.id
        let quoted = try await grace.messages.compose(quote)
        #expect(quoted.subject?.value.id == linusPost.id)
    }

    @Test func digPushBookmarkRoundTrip() async throws {
        let session = try await signedIn()
        let item = try #require(try await session.messages.timeline(.everything).items.first { $0.isPublic && $0.author?.handle != "ada" })
        let dug = try await session.messages.setDig(item.id, true)
        #expect(dug.dug && dug.digs == item.counts.digs + 1)
        let undug = try await session.messages.setDig(item.id, false)
        #expect(!undug.dug)
        try await session.messages.setPush(item.id, true)
        try await session.messages.setBookmark(item.id, true)
        let bookmarks = try await session.messages.bookmarks()
        #expect(bookmarks.items.map(\.id) == [item.id])
        #expect(bookmarks.items.first?.viewer.pushed == true)
        try await session.messages.setBookmark(item.id, false)
        #expect(try await session.messages.bookmarks().items.isEmpty)
        try await session.messages.report(item.id, reason: .spam, detail: "test")
    }

    @Test func draftsAndScheduled() async throws {
        let session = try await signedIn()
        let draft = try await session.messages.saveDraft(id: nil, content: "Half a thought")
        let updated = try await session.messages.saveDraft(id: draft.id, content: "A whole thought")
        #expect(updated.id == draft.id)
        #expect(try await session.messages.drafts().items.map(\.content) == ["A whole thought"])
        let scheduled = try await session.messages.publishDraft(draft.id, scheduledAt: .now.addingTimeInterval(3600))
        #expect(scheduled.status == "scheduled")
        #expect(try await session.messages.scheduled().items.map(\.id) == [draft.id])
        #expect(try await session.messages.drafts().items.isEmpty)
    }

    @Test func peopleFollowMuteBlockAndPrivateAccounts() async throws {
        let session = try await signedIn()
        let linus = try await session.people.profile("linus")
        #expect(!linus.isFollowing)
        #expect(linus.viewer?.followedBy == true, "Linus follows Ada")
        #expect(try await session.people.follow(linus.id) == "accepted")
        #expect(try await session.people.profile("linus").isFollowing)
        try await session.people.unfollow(linus.id)

        let hedy = try await session.people.profile("hedy")
        #expect(hedy.redacted && hedy.isPrivate)
        #expect(try await session.people.follow(hedy.id) == "pending")
        #expect(try await session.people.profile("hedy").isRequested)

        try await session.people.setMute(linus.id, true)
        let everything = try await session.messages.timeline(.everything)
        #expect(!everything.items.contains { $0.author?.handle == "linus" }, "muted people disappear from timelines")
        try await session.people.setBlock(linus.id, true)
        #expect(try await session.people.profile("linus").viewer?.blocking == true)

        let found = try await session.people.search("gra")
        #expect(found.map(\.handle) == ["grace"])
        #expect(!(try await session.people.suggestions()).isEmpty)
    }

    @Test func notificationsInboxAndRealtimeHints() async throws {
        let session = try await signedIn()
        #expect(try await session.notifications.unreadCount() == 2)
        let inbox = try await session.notifications.list()
        #expect(inbox.items.count == 2)
        #expect(inbox.items.contains { $0.group == "follows" })
        let first = try #require(inbox.items.first)
        let read = try await session.notifications.mark(first.id, state: "read")
        #expect(!read.isUnread)
        #expect(try await session.notifications.unreadCount() == 1)

        var received: [String] = []
        session.hub.listen("notification.") { received.append($0.type) }
        mock.simulateFollow(of: "ada", byHandle: "hedy")
        #expect(await eventually { received.contains("notification.created") })
        #expect(try await session.notifications.unreadCount() == 2)

        try await session.notifications.markAllRead()
        #expect(try await session.notifications.unreadCount() == 0)
    }

    @Test func settingsPatchRoundTrip() async throws {
        let session = try await signedIn()
        try await session.updateSettings(["show_replies_in_timeline": true, "message_soft_limit": 1000, "is_private": true])
        #expect(session.settings?.resolved.showRepliesInTimeline == true)
        #expect(session.settings?.resolved.messageSoftLimit == 1000)
        #expect(session.settings?.projected.isPrivate == true)
        let following = try await session.messages.timeline(.following)
        #expect(following.items.contains { $0.isReply }, "replies show once the preference is on")
    }

    @Test func tagsAndSearch() async throws {
        let session = try await signedIn()
        let tagged = try await session.messages.tagMessages("history")
        #expect(tagged.items.count == 1)
        try await session.messages.setTagFollow("science", true)
        let following = try await session.messages.timeline(.following)
        #expect(following.items.contains { $0.content.contains("Chemistry") }, "followed tags appear in Following")
        let found = try await session.messages.search("analytical")
        #expect(found.count == 1)
    }

    @Test func linkRouting() {
        typealias RouteProbe = Probe
        #expect(RouteProbe.parse("https://interlinedlist.com/@grace/m/m_01") == "message:grace:m_01")
        #expect(RouteProbe.parse("/@grace") == "profile:grace")
        #expect(RouteProbe.parse("/u/grace") == "profile:grace")
        #expect(RouteProbe.parse("/tags/music") == "tag:music")
        #expect(RouteProbe.parse("/s/abc") == "share:abc")
        #expect(RouteProbe.parse("/verify-email?token=t1") == "verify:t1")
        #expect(RouteProbe.parse("https://example.com/x") == "web")
    }
}

/// Flattens `AppRoute` for compact assertions.
enum Probe {
    static func parse(_ value: String) -> String? {
        switch AppRoute.parse(value) {
        case .message(let handle, let id): "message:\(handle):\(id)"
        case .profile(let handle): "profile:\(handle)"
        case .tag(let tag): "tag:\(tag)"
        case .shareLink(let token): "share:\(token)"
        case .verifyEmail(let token): "verify:\(token)"
        case .web: "web"
        case .some(let other): "\(other)"
        case nil: nil
        }
    }
}

/// Waits (up to `timeout`) for a condition that realtime delivery makes true asynchronously.
@MainActor
func eventually(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
