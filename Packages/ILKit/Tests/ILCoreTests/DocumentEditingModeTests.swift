import Foundation
import ILMock
import Testing
@testable import ILCore

/// Which editor a document window uses (D-22, spec 7.3 step 5) and the Markdown fallback's
/// read-only mode.
@MainActor
struct DocumentEditingModeTests {
    let mock = MockInterlinedList()

    @Test func chooseLiveOnlyWhenTheEngineIsBuiltInAndTheSchemaMatches() {
        #expect(DocumentEditingMode.choose(appSchemaVersion: "abc", serverSchemaVersion: "abc") == .live)
        // A server that doesn't report a schema: edit live (the sync service makes the same call).
        #expect(DocumentEditingMode.choose(appSchemaVersion: "abc", serverSchemaVersion: nil) == .live)
        // A newer schema: read-only, and no Markdown writes that could drop what the app doesn't know.
        #expect(DocumentEditingMode.choose(appSchemaVersion: "abc", serverSchemaVersion: "def")
                == .markdownReadOnly(DocumentEditingMode.newerSchemaMessage))
        // No Yjs engine in this build (a clone without the yrs library): the D-2 Markdown editor.
        #expect(DocumentEditingMode.choose(appSchemaVersion: nil, serverSchemaVersion: "abc") == .markdown)
        #expect(DocumentEditingMode.choose(appSchemaVersion: nil, serverSchemaVersion: nil) == .markdown)
    }

    @Test func readOnlyMarkdownEditorNeverWrites() async throws {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let session = try #require(manager.active)
        let created = try await session.documents.create(title: "Newer", markdown: "one")
        let editor = DocumentEditor(session: session, documentID: created.id, autosaveDelay: .milliseconds(20))
        editor.readOnlyReason = DocumentEditingMode.newerSchemaMessage
        await editor.open()
        #expect(editor.document?.canEdit == true, "the person may edit…")
        #expect(!editor.canEdit, "…but this build can't, for this document")
        editor.text = "changed"
        await editor.flush()
        try await Task.sleep(for: .milliseconds(60))
        #expect(try await session.documents.document(created.id).markdown == "one")
        #expect(editor.status != .saving)
    }

    @Test func linkSheetInput() {
        #expect(LinkInput.normalized("  interlinedlist.com/help ") == "https://interlinedlist.com/help")
        #expect(LinkInput.normalized("http://example.com") == "http://example.com")
        #expect(LinkInput.normalized("mailto:ada@example.com") == "mailto:ada@example.com")
        #expect(LinkInput.normalized("/docs/d_1") == "/docs/d_1")
        #expect(LinkInput.normalized("   ") == nil)
        #expect(LinkInput.normalized("not a url") == nil)
    }
}
