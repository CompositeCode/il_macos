import Foundation
import ILMock
import Testing
@testable import ILCore

/// Media pipeline, AI writing assistant and cross-post targets against the mock API.
@MainActor
struct ComposerServicesTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    @Test func uploadBecomesReadyAndTakesAltText() async throws {
        let session = try await signedIn()
        var readyEvents: [String] = []
        session.hub.listen("media.ready") { readyEvents.append($0.data?["id"]?.stringValue ?? "") }
        let id = try await session.media.upload(Data(repeating: 1, count: 2048), filename: "moth.png", contentType: "image/png", purpose: "message")
        let ready = try await session.media.waitUntilReady(id)
        #expect(ready.isReady)
        #expect(await eventually { readyEvents == [id] })
        try await session.media.setAltText(id, "A moth taped into a logbook")
        #expect(try await session.media.status(id).altText == "A moth taped into a logbook")
    }

    @Test func integrationsAndSplitPreview() async throws {
        let session = try await signedIn()
        let all = try await session.integrations.list()
        #expect(all.map(\.platform) == ["mastodon", "bluesky", "github"])
        let accounts = all.filter(\.isCrossPostTarget)
        #expect(accounts.map(\.platform) == ["mastodon", "bluesky"], "GitHub isn't a cross-post target")
        let long = String(repeating: "word ", count: 80)
        let split = try await session.integrations.splitPreview(content: long, accountIDs: accounts.map(\.id))
        let bluesky = try #require(split.first { $0.platform == "bluesky" })
        #expect(bluesky.limit == 300)
        #expect(bluesky.partCount > 1)
        #expect(split.first { $0.platform == "mastodon" }?.partCount == 1)
    }

    @Test func writingAssistantStreamsAndFinishes() async throws {
        let session = try await signedIn()
        #expect(try await session.ai.status().enabled)
        var deltas: [String] = []
        var output: JSONValue?
        for try await update in session.ai.preview(feature: "compose_assist", input: ["text": "hello world"], options: ["action": "rewrite"]) {
            switch update {
            case .delta(let text): deltas.append(text)
            case .done(let value): output = value
            case .started: break
            }
        }
        #expect(output?.stringValue == "Rewritten: hello world")
        #expect(deltas.last == "Rewritten: hello world", "deltas assemble in seq order")
    }

    @Test func suggestTagsAndThreadSplit() async throws {
        let session = try await signedIn()
        var tags: JSONValue?
        for try await update in session.ai.preview(feature: "suggest_tags", input: ["text": "Debugging computers with moths"]) {
            if case .done(let value) = update { tags = value }
        }
        #expect(tags?["tags"]?.arrayValue?.compactMap(\.stringValue) == ["debugging", "computers", "moths"])
        var parts: JSONValue?
        for try await update in session.ai.preview(feature: "compose_assist", input: ["text": .string(String(repeating: "thread ", count: 60))], options: ["action": "make_thread"]) {
            if case .done(let value) = update { parts = value }
        }
        #expect((parts?["parts"]?.arrayValue?.count ?? 0) > 1)
    }

    @Test func freePlanIsRefusedAI() async throws {
        let session = try await signedIn(MockAccounts.terms)
        let status = try await session.ai.status()
        #expect(!status.enabled)
        #expect(status.reason == "plan_required")
        #expect(session.can(\.useAi) == false)
        await #expect(throws: ILError.self) {
            for try await _ in session.ai.preview(feature: "compose_assist", input: ["text": "x"]) {}
        }
    }
}

@MainActor
struct DMAttachmentTests {
    @Test func directMessageWithImages() async throws {
        let mock = MockInterlinedList()
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let session = try #require(manager.active)
        let conversation = try #require(try await session.directMessages.conversations().items.first)
        let image = try await session.media.upload(Data(repeating: 7, count: 512), filename: "a.png", contentType: "image/png", purpose: "dm")
        _ = try await session.media.waitUntilReady(image)
        var request = DMSendRequest(body: "", replyToID: nil)
        request.mediaIDs = [image]
        let sent = try await session.directMessages.send(request, in: conversation.id)
        #expect(sent.media.map { $0.id } == [image])
    }
}

@MainActor
struct SeriesTests {
    @Test func messageAndArticleSeries() async throws {
        let mock = MockInterlinedList()
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let session = try #require(manager.active)
        var id: String?
        var output: JSONValue?
        for try await update in session.ai.preview(feature: "schedule_series", input: ["topic": "Steam engines"], options: ["kind": "messages"]) {
            if case .started(let value) = update { id = value }
            if case .done(let value) = update { output = value }
        }
        #expect(output?["parts"]?.arrayValue?.count == 3)
        let applied = try await session.ai.confirm(generationID: try #require(id), edits: ["parts": ["One", "Two"]])
        #expect(applied["scheduled_message_ids"]?.arrayValue?.count == 2)
        #expect(try await session.messages.scheduled().items.map(\.content).sorted() == ["One", "Two"])

        var articleID: String?
        for try await update in session.ai.preview(feature: "schedule_series", input: ["topic": "Looms"], options: ["kind": "articles"]) {
            if case .started(let value) = update { articleID = value }
        }
        let made = try await session.ai.confirm(generationID: try #require(articleID))
        #expect(made["document_ids"]?.arrayValue?.count == 3)
        #expect(made["folder_id"] != nil)
    }
}
