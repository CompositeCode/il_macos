import Foundation
import ILMock
import Testing
@testable import ILCore

/// Phase 3 Documents flows through the real services, generated client and middlewares against the mock API.
@MainActor
struct DocumentsFlowTests {
    let mock = MockInterlinedList()

    func signedIn(_ email: String = MockAccounts.ada) async throws -> Session {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: email, password: MockAccounts.password)
        return try #require(manager.active)
    }

    /// Signing in starts the session, realtime included.
    func started(_ email: String = MockAccounts.ada) async throws -> Session { try await signedIn(email) }

    // MARK: Browser and creating

    @Test func browserScopesTreeAndSearch() async throws {
        let session = try await signedIn()
        let mine = try await session.documents.list(scope: .mine)
        #expect(mine.items.contains { $0.title == "Welcome to Documents" })
        #expect(!mine.items.contains { $0.title == "Old draft" }, "trashed documents stay in Trash")
        #expect(!mine.items.contains { $0.isTemplate }, "templates stay in the Templates folder")
        let published = try #require(mine.items.first { $0.title == "Notes on the Analytical Engine" })
        #expect(published.isPublished)

        let shared = try await session.documents.list(scope: .shared)
        let compiler = try #require(shared.items.first)
        #expect(compiler.title == "Compiler notes")
        #expect(compiler.myRole == .editor)
        #expect(compiler.ownerHandle == "grace")

        let trash = try await session.documents.list(scope: .trash)
        #expect(trash.items.map(\.title) == ["Old draft"])

        let search = try await session.documents.list(scope: .mine, query: "mill and the store")
        #expect(search.items.map(\.title) == ["Engine design"], "search matches content as well as titles")

        let tree = try await session.documents.tree()
        #expect(tree.templatesFolder?.displayName == "Templates")
        let projects = try #require(tree.folders.first { $0.name == "Projects" })
        #expect(tree.children(of: projects.id).map(\.name) == ["Engine"])
    }

    @Test func createBlankAndFromTemplateAndSeedDefaults() async throws {
        let session = try await signedIn()
        let blank = try await session.documents.create(title: "Plans", visibility: .link, markdown: "# Plans")
        #expect(blank.markdown == "# Plans")
        #expect(blank.visibility == "link")
        #expect(blank.isOwner)

        let seeded = try await session.documents.seedDefaultTemplates()
        #expect(seeded.contains("Recipe"))
        #expect(!seeded.contains("Meeting Notes"), "an existing template isn't seeded twice")
        let again = try await session.documents.seedDefaultTemplates()
        #expect(again.isEmpty, "seeding is idempotent")

        let templates = try await session.documents.templates()
        let recipe = try #require(templates.first { $0.title == "Recipe" })
        let fromTemplate = try await session.documents.create(fromTemplate: recipe.id, title: "Pancakes")
        #expect(fromTemplate.title == "Pancakes")
        #expect(fromTemplate.markdown?.contains("## Ingredients") == true)
        #expect(!fromTemplate.isTemplate)
    }

    @Test func freePlanLimitIsEnforced() async throws {
        let session = try await signedIn("linus@example.com")
        for index in 0..<5 { _ = try await session.documents.create(title: "Doc \(index)") }
        do {
            _ = try await session.documents.create(title: "One too many")
            Issue.record("expected limit_reached")
        } catch let error as ILError {
            #expect(error.code == "limit_reached")
        }
    }

    // MARK: Folders, rename, move

    @Test func foldersNestRenameMoveAndDelete() async throws {
        let session = try await signedIn()
        let parent = try await session.documents.createFolder(name: "Research")
        let child = try await session.documents.createFolder(name: "Papers", parentID: parent.id)
        #expect(child.parentID == parent.id)
        await #expect(throws: ILError.self, "names over 80 characters are refused") {
            _ = try await session.documents.createFolder(name: String(repeating: "x", count: 81))
        }
        let renamed = try await session.documents.renameFolder(child.id, to: "Preprints")
        #expect(renamed.name == "Preprints")
        let moved = try await session.documents.moveFolder(child.id, toParent: nil)
        #expect(moved.parentID == nil, "explicit null moves the folder to the top level")
        _ = try await session.documents.moveFolder(child.id, toParent: parent.id)

        let doc = try await session.documents.create(title: "Draft", folderID: child.id)
        let renamedDoc = try await session.documents.update(doc.id, title: "Final", slug: "final")
        #expect(renamedDoc.title == "Final")
        #expect(renamedDoc.slug == "final")
        let movedDoc = try await session.documents.move(doc.id, toFolder: parent.id)
        #expect(movedDoc.folderID == parent.id)
        let rootDoc = try await session.documents.move(doc.id, toFolder: nil)
        #expect(rootDoc.folderID == nil)
        _ = try await session.documents.move(doc.id, toFolder: child.id)

        try await session.documents.deleteFolder(child.id)
        let after = try await session.documents.document(doc.id)
        #expect(after.folderID == parent.id, "documents move to the parent when a folder is deleted")
        let tree = try await session.documents.tree()
        #expect(!tree.folders.contains { $0.id == child.id })
    }

    // MARK: Autosave and conflicts

    @Test func autosaveSendsIfMatchAndResolvesConflicts() async throws {
        let session = try await signedIn()
        let created = try await session.documents.create(title: "Autosave", markdown: "one")
        let editor = DocumentEditor(session: session, documentID: created.id, autosaveDelay: .milliseconds(50))
        await editor.open()
        #expect(editor.text == "one")
        #expect(editor.version == created.version)

        editor.text = "one two"
        #expect(editor.status == .edited)
        #expect(await eventually { editor.status == .saved })
        #expect(editor.version == created.version + 1)
        #expect(try await session.documents.document(created.id).markdown == "one two")

        // Without If-Match the server refuses; a stale ETag is a version conflict.
        await #expect(throws: ILError.self) {
            _ = try await session.documents.saveContent(created.id, markdown: "x", ifMatch: "W/\"1\"")
        }

        // Someone else writes content: the next save conflicts and the merge sheet appears.
        mock.simulateContentWrite(documentID: created.id, markdown: "theirs")
        editor.text = "mine"
        await editor.flush()
        let conflict = try #require(editor.conflict)
        #expect(conflict.mine == "mine")
        #expect(conflict.theirs == "theirs")
        #expect(editor.status == .notSaved("Changed elsewhere"))

        await editor.resolve(.keepMine)
        #expect(editor.conflict == nil)
        #expect(editor.status == .saved)
        #expect(try await session.documents.document(created.id).markdown == "mine")

        mock.simulateContentWrite(documentID: created.id, markdown: "theirs again")
        editor.text = "mine again"
        await editor.flush()
        await editor.resolve(.takeTheirs)
        #expect(editor.text == "theirs again")
        #expect(!editor.isDirty)

        mock.simulateContentWrite(documentID: created.id, markdown: "B")
        editor.text = "A"
        await editor.flush()
        let draft = try #require(editor.conflict).mergeDraft
        #expect(draft.contains("A") && draft.contains("B"))
        await editor.resolve(.merged("A and B"))
        #expect(try await session.documents.document(created.id).markdown == "A and B")
        await editor.close()
    }

    @Test func liveEditGuardStopsAutosaveAndMerges() async throws {
        let session = try await started()
        let id = try #require(mock.documentID(titled: "Engine design"))
        let editor = DocumentEditor(session: session, documentID: id, autosaveDelay: .seconds(30))
        await editor.open()
        #expect(await eventually { mock.realtime.requestedChannels.contains("doc/\(id)") })

        // No local changes: the editor takes the live text.
        mock.simulateLiveEdit(documentID: id, byHandle: "grace", markdown: "# Engine design\n\nGrace was here.")
        #expect(await eventually { editor.text.contains("Grace was here") })
        #expect(editor.status == .saved)

        // Local changes: autosave stops and the merge sheet asks.
        editor.text = "# Engine design\n\nAda's edit."
        mock.simulateLiveEdit(documentID: id, byHandle: "grace", markdown: "# Engine design\n\nGrace again.")
        #expect(await eventually { editor.conflict != nil })
        #expect(editor.conflict?.reason == .liveEdit)
        await editor.flush()
        #expect(try await session.documents.document(id).markdown?.contains("Grace again") == true, "nothing is written while paused")

        await editor.resolve(.merged("# Engine design\n\nAda's edit.\n\nGrace again."))
        #expect(try await session.documents.document(id).markdown?.contains("Ada's edit.\n\nGrace again.") == true)

        // Our own write echoes back as doc.update with our id and is ignored.
        editor.text += "\n\nMore."
        await editor.flush()
        try await Task.sleep(for: .milliseconds(150))
        #expect(editor.conflict == nil)
        #expect(editor.status == .saved)
        await editor.close()
    }

    // MARK: Comments and versions

    @Test func commentsQuoteReplyEditResolveAndDelete() async throws {
        let session = try await signedIn()
        let id = try #require(mock.documentID(titled: "Welcome to Documents"))
        let existing = try await session.documents.comments(id)
        #expect(existing.first?.quote == "Documents are written in **Markdown**.")

        let quote = String(repeating: "q", count: 600)
        let comment = try await session.documents.addComment(id, body: "Check this", quote: quote)
        #expect(comment.quote?.count == 500, "quotes are trimmed to 500 characters")
        let reply = try await session.documents.addComment(id, body: "Done", parentID: comment.id)
        #expect(reply.parentID == comment.id)
        #expect(reply.quote == nil)

        let edited = try await session.documents.editComment(id, commentID: comment.id, body: "Check this, please")
        #expect(edited.isEdited)

        let resolvedAt = try await session.documents.resolveComment(id, commentID: comment.id, resolved: true)
        #expect(resolvedAt != nil)
        #expect(!(try await session.documents.comments(id)).contains { $0.id == comment.id }, "resolved threads are hidden by default")
        #expect(try await session.documents.comments(id, includeResolved: true).contains { $0.id == comment.id && $0.isResolved })
        try await session.documents.resolveComment(id, commentID: comment.id, resolved: false)
        #expect(try await session.documents.comments(id).contains { $0.id == comment.id })

        try await session.documents.deleteComment(id, commentID: comment.id)
        #expect(!(try await session.documents.comments(id, includeResolved: true)).contains { $0.id == comment.id || $0.id == reply.id })
    }

    @Test func versionsSaveViewRestoreAndLiveRefresh() async throws {
        let session = try await started()
        let created = try await session.documents.create(title: "Versioned", markdown: "v1")
        let editor = DocumentEditor(session: session, documentID: created.id, autosaveDelay: .milliseconds(20))
        await editor.open()
        let named = try await session.documents.saveVersion(created.id, label: "Before rewrite")
        #expect(named.isNamed)
        #expect(await eventually { editor.versionsStamp == 1 }, "doc.version_created refreshes the list live")

        editor.text = "v2"
        await editor.flush()
        let versions = try await session.documents.versions(created.id)
        #expect(versions.contains { $0.label == "Before rewrite" })
        let viewed = try await session.documents.version(created.id, versionID: named.id)
        #expect(viewed.markdown == "v1")

        let changed = try await session.documents.restoreVersion(created.id, versionID: named.id)
        #expect(changed)
        #expect(try await session.documents.document(created.id).markdown == "v1")
        // The restore arrives as a server-side doc.update; with no local changes the editor follows it.
        #expect(await eventually { editor.text == "v1" })
        await editor.close()
    }

    // MARK: Sharing

    @Test func sharingGrantRoleLinkOnceRevokeOrgAndWatch() async throws {
        let session = try await started()
        let doc = try await session.documents.create(title: "Shared plans")
        let sharing = session.sharing

        let grant = try await sharing.grant(.documents, doc.id, handle: "@linus", role: .viewer)
        #expect(grant.handle == "linus")
        #expect(grant.role == .viewer)
        let changed = try await sharing.changeRole(.documents, doc.id, grantID: grant.id, role: .editor)
        #expect(changed.role == .editor)

        let orgID = try #require(session.organizations.first?.id)
        let orgGrant = try await sharing.grant(.documents, doc.id, orgID: orgID, role: .commenter)
        #expect(orgGrant.title == "All members of Analytical Society")

        let invite = try await sharing.invite(.documents, doc.id, email: "mary.s@example.com", role: .viewer)
        #expect(invite.email == "mary.s@example.com")

        let link = try await sharing.createLink(.documents, doc.id, role: .commenter, expiry: .sevenDays, password: "secret")
        let token = try #require(link.token, "the token is shown once, at creation")
        #expect(link.hasPassword)
        #expect(link.expiresAt != nil, "the expiry reaches the server even though the generated client omits it")

        var access = try await sharing.access(.documents, doc.id)
        #expect(access.myRole == .owner)
        #expect(Set(access.grants.map(\.id)) == [grant.id, orgGrant.id])
        #expect(access.invites.map(\.id) == [invite.id])
        #expect(access.links.count == 1)
        #expect(access.links.first?.token == nil, "the token isn't shown again")
        #expect(access.assignableRoles == [.viewer, .commenter, .editor, .manager])

        await #expect(throws: ILError.self, "a password-protected link needs its password") {
            _ = try await sharing.resolveLink(token: token)
        }
        let target = try await sharing.resolveLink(token: token, password: "secret")
        #expect(target.resourceID == doc.id)

        try await sharing.revokeLink(.documents, doc.id, linkID: link.id)
        try await sharing.revoke(.documents, doc.id, grantID: grant.id)
        try await sharing.revokeInvite(.documents, doc.id, inviteID: invite.id)
        access = try await sharing.access(.documents, doc.id)
        #expect(access.links.isEmpty)
        #expect(access.grants.map(\.id) == [orgGrant.id])
        #expect(access.invites.isEmpty)

        try await sharing.setVisibility(.documents, doc.id, visibility: "org", orgID: orgID)
        #expect(try await session.documents.document(doc.id).visibility == "org")

        try await sharing.watch(.documents, doc.id)
        #expect(try await session.documents.list(scope: .watching).items.map(\.id) == [doc.id])
        #expect(try await session.documents.document(doc.id).watching)
        try await sharing.unwatch(.documents, doc.id)
        #expect(try await session.documents.list(scope: .watching).items.isEmpty)

        // Folders share through the same component.
        let folder = try await session.documents.createFolder(name: "Team")
        _ = try await sharing.grant(.docFolders, folder.id, handle: "linus", role: .viewer)
        #expect(try await sharing.access(.docFolders, folder.id).grants.count == 1)
    }

    @Test func editorsCanOnlyShareUpToTheirRoleAndCanLeave() async throws {
        let session = try await signedIn()
        let id = try #require(mock.documentID(titled: "Compiler notes"))
        let access = try await session.sharing.access(.documents, id)
        #expect(access.myRole == .editor)
        #expect(access.assignableRoles == [.viewer, .commenter, .editor])
        try await session.sharing.leave(.documents, id, userID: session.me.id)
        #expect(try await session.documents.list(scope: .shared).items.isEmpty)
    }

    // MARK: Trash, export, publish

    @Test func trashAndRestore() async throws {
        let session = try await signedIn()
        let doc = try await session.documents.create(title: "Ephemeral")
        try await session.documents.delete(doc.id)
        #expect(try await session.documents.list(scope: .trash).items.contains { $0.id == doc.id })
        #expect(!(try await session.documents.list(scope: .mine)).items.contains { $0.id == doc.id })
        let restored = try await session.documents.restore(doc.id)
        #expect(restored.id == doc.id)
        #expect(try await session.documents.list(scope: .mine).items.contains { $0.id == doc.id })
    }

    @Test func exportTextAndJobs() async throws {
        let session = try await started()
        let id = try #require(mock.documentID(titled: "Engine design"))
        #expect(try await session.documents.export(id, format: "md") == .text("# Engine design\n\nThe mill and the store."))
        guard case .text(let html) = try await session.documents.export(id, format: "html") else {
            Issue.record("expected HTML text")
            return
        }
        #expect(html.contains("<h1>Engine design</h1>"), "text/html is accepted even though the contract only lists text/markdown")

        let runner = JobRunner(session: session, pollInterval: .milliseconds(100))
        let pdf = try await runner.run("PDF export") {
            guard case .job(let exportID) = try await session.documents.export(id, format: "pdf") else { throw ILError(kind: .unexpected, message: "no job") }
            return exportID
        }
        #expect(pdf.status == "ready")
        #expect(pdf.downloadURL != nil)

        let tree = try await session.documents.tree()
        let projects = try #require(tree.folders.first { $0.name == "Projects" })
        let zip = try await runner.run("Folder export") { try await session.documents.exportFolder(projects.id) }
        #expect(zip.downloadURL?.pathExtension == "zip")
        #expect(runner.active.isEmpty)
    }

    @Test func publishUpdateAndUnpublish() async throws {
        let session = try await signedIn()
        let doc = try await session.documents.create(title: "Hello, Blog!", markdown: "# Hello")
        var request = PublishRequest(slug: PublishRequest.slug(from: doc.title))
        #expect(request.slug == "hello-blog")
        request.excerpt = "A greeting."
        request.tags = PublishRequest.tags(from: "news, mac ,")
        #expect(request.tags == ["news", "mac"])
        #expect(request.json["announce"] == nil, "announce is omitted unless ticked")

        var bad = request
        bad.slug = "-Bad Slug"
        await #expect(throws: ILError.self) { _ = try await session.documents.publish(doc.id, bad) }
        bad = request
        bad.tags = (0..<11).map { "t\($0)" }
        #expect(bad.validationMessage != nil)

        let published = try await session.documents.publish(doc.id, request)
        #expect(published.blog?.isPublished == true)
        #expect(published.blog?.slug == "hello-blog")
        #expect(published.blog?.tags == ["news", "mac"])
        #expect(published.visibility == "public", "publishing makes the document public")

        request.excerpt = "Updated."
        request.postAnnouncement = true
        request.announcementText = "New post!"
        request.syndicationAccountIDs = ["sa_0000000000000000000000000M"]
        #expect(request.json["announce"]?["syndication"]?["targets"]?.arrayValue?.count == 1)
        let updated = try await session.documents.publish(doc.id, request)
        #expect(updated.blog?.excerpt == "Updated.")
        #expect(updated.blog?.announced == true)

        var scheduled = PublishRequest(slug: "later")
        scheduled.publishAt = Date.now.addingTimeInterval(30 * 86_400 * 365)
        let other = try await session.documents.create(title: "Later")
        #expect(try await session.documents.publish(other.id, scheduled).blog?.isScheduled == true)

        try await session.documents.unpublish(doc.id)
        #expect(try await session.documents.document(doc.id).blog == nil)
    }

    // MARK: Pure helpers

    @Test func markdownToolbarTransforms() {
        func run(_ action: MarkdownAction, _ text: String, _ location: Int, _ length: Int) -> MarkdownFormatting.Result {
            MarkdownFormatting.apply(action, to: text, selection: NSRange(location: location, length: length))
        }
        #expect(run(.bold, "hello world", 6, 5).text == "hello **world**")
        #expect(run(.bold, "hello **world**", 8, 5).text == "hello world", "bold toggles off")
        let empty = run(.italic, "", 0, 0)
        #expect(empty.text == "*italic text*")
        #expect(empty.selection == NSRange(location: 1, length: 11))
        #expect(run(.strikethrough, "a b", 2, 1).text == "a ~~b~~")
        #expect(run(.inlineCode, "x", 0, 1).text == "`x`")
        #expect(run(.link, "site", 0, 4).text == "[site](https://)")
        #expect(run(.heading2, "Title", 0, 0).text == "## Title")
        #expect(run(.heading1, "## Title", 0, 0).text == "# Title")
        #expect(run(.heading2, "## Title", 0, 0).text == "Title", "same heading toggles off")
        #expect(run(.bulletList, "a\nb", 0, 3).text == "- a\n- b")
        #expect(run(.bulletList, "- a\n- b", 0, 7).text == "a\nb")
        #expect(run(.numberedList, "a\nb", 0, 3).text == "1. a\n2. b")
        #expect(run(.taskList, "a", 0, 0).text == "- [ ] a")
        #expect(run(.quote, "a", 0, 1).text == "> a")
        #expect(run(.codeBlock, "para\nlet x", 5, 5).text == "para\n\n```\nlet x\n```\n")
        #expect(run(.rule, "a", 1, 0).text == "a\n\n---\n")
        #expect(run(.table, "", 0, 0).text.hasPrefix("| Column 1 | Column 2 |\n| --- | --- |"))
        let image = MarkdownFormatting.image(alt: "A [cat]", url: "https://x/y.png", in: "", selection: NSRange(location: 0, length: 0))
        #expect(image.text == "![A [cat](https://x/y.png)\n")
        #expect(ShareRole.assignable(by: .commenter) == [.viewer, .commenter])
    }
}
