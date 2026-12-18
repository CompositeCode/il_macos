import Foundation
import ILMock
import Testing
@testable import ILCore

/// Send to… (SPECIFICATION.md 12) against the mock API.
@MainActor
struct SendToFlowTests {
    let mock = MockInterlinedList()

    func signedIn() async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        return try #require(manager.active)
    }

    @Test func messagesToNewListWithEditedPreviewAndUndo() async throws {
        let session = try await signedIn()
        let messages = try await session.messages.timeline(.everything).items.prefix(2).map(\.id)
        var preview = try await session.sendTo.preview(.messages(Array(messages)), to: .newList)
        #expect(preview.rows.count == 2)
        #expect(preview.fields.map(\.key).contains("content"))
        preview.title = "Saved messages"
        let result = try await session.sendTo.commit(.messages(Array(messages)), to: .newList, preview: preview)
        let listID = try #require(result.listID)
        #expect(try await session.lists.list(listID).title == "Saved messages")
        #expect(try await session.lists.rows(listID).items.count == 2)
        try await session.sendTo.undo(result.opID)
        #expect(try await session.lists.lists(scope: "trash").map(\.id).contains(listID))
    }

    @Test func rowsIntoExistingListUseMapping() async throws {
        let session = try await signedIn()
        let reading = try #require(try await session.lists.lists().first { $0.title == "Reading log" })
        let rows = try await session.lists.rows(reading.id).items
        var options = SendOptions()
        options.mapping = ["title": "title"]
        let preview = try await session.sendTo.preview(.rows(listID: reading.id, ids: [rows[0].id]), to: .intoList(id: reading.id), options: options)
        #expect(preview.mapping["title"] == "title")
        let result = try await session.sendTo.commit(.rows(listID: reading.id, ids: [rows[0].id]), to: .intoList(id: reading.id), options: options, preview: preview)
        #expect(result.appendedRowIDs.count == 1)
        #expect(try await session.lists.rows(reading.id).items.count == rows.count + 1)
    }

    @Test func selectionToMessageDraftAndThread() async throws {
        let session = try await signedIn()
        let preview = try await session.sendTo.preview(.selection("- [x] Wind the engine\n- Oil the gears"), to: .newMessage)
        #expect(!preview.message.isEmpty)
        let result = try await session.sendTo.commit(.selection("- [x] Wind the engine\n- Oil the gears"), to: .newMessage, preview: preview)
        #expect(result.draftMessageIDs.count == 1)
        var options = SendOptions()
        options.asThread = true
        let thread = try await session.sendTo.preview(.selection("- One\n- Two"), to: .newMessage, options: options)
        #expect(thread.parts.count >= 1)
        let listPreview = try await session.sendTo.preview(.selection("- [x] Wind the engine\n- Oil the gears"), to: .newList)
        #expect(listPreview.rows.first?["done"] == .bool(true))
    }

    @Test func appendToDocumentAsEmbedAndUndo() async throws {
        let session = try await signedIn()
        let docs = try await session.documents.list(scope: .mine)
        let doc = try #require(docs.items.first { !$0.title.isEmpty })
        let reading = try #require(try await session.lists.lists().first { $0.title == "Reading log" })
        var options = SendOptions()
        options.insertAsEmbed = true
        let preview = try await session.sendTo.preview(.lists([reading.id]), to: .intoDocument(id: doc.id, afterHeading: nil), options: options)
        #expect(preview.markdown.contains("\"il-embed\""))
        let before = try await session.documents.document(doc.id).markdown
        let result = try await session.sendTo.commit(.lists([reading.id]), to: .intoDocument(id: doc.id, afterHeading: nil), options: options, preview: preview)
        #expect(result.appendedDocumentID == doc.id)
        #expect((try await session.documents.document(doc.id).markdown ?? "").contains("il-embed"))
        try await session.sendTo.undo(result.opID)
        #expect(try await session.documents.document(doc.id).markdown == before)
    }

    @Test func enhanceWithAI() async throws {
        let session = try await signedIn()
        let messages = try await session.messages.timeline(.everything).items.prefix(1).map(\.id)
        var preview = try await session.sendTo.preview(.messages(Array(messages)), to: .newDocument)
        var generation: String?
        for try await update in session.enhanceSend(.messages(Array(messages)), to: .newDocument) {
            if case .started(let id) = update { generation = id }
            if case .done(let output) = update { preview.apply(output) }
        }
        #expect(preview.markdown.contains("Enhanced"))
        let result = try await session.sendTo.commit(.messages(Array(messages)), to: .newDocument, preview: preview, aiGenerationID: generation)
        #expect(result.documentID != nil)
    }
}
