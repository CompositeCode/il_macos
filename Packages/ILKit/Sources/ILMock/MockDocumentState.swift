import Foundation
import ILCore

/// Documents, folders, comments, versions and sharing for the mock API, seeded on first use.
final class MockDocumentStore: @unchecked Sendable {
    struct Doc {
        var id: String
        var owner: String
        var title: String
        var folderID: String?
        var visibility = "private"
        var orgID: String?
        var markdown: String
        var version = 1
        var slug: String?
        var createdAt: Date
        var updatedAt: Date
        var deleted = false
        var isTemplate = false
        var blog: [String: JSONValue]?
    }

    struct Folder {
        var id: String
        var owner: String
        var name: String
        var parentID: String?
        var isTemplates = false
        var createdAt: Date
    }

    struct Comment {
        var id: String
        var doc: String
        var author: String
        var parentID: String?
        var body: String
        var quote: String?
        var createdAt: Date
        var editedAt: Date?
        var resolvedAt: Date?
    }

    struct Version {
        var id: String
        var doc: String
        var kind: String
        var label: String?
        var markdown: String
        var createdBy: String?
        var createdAt: Date
    }

    struct Grant {
        var id: String
        var resourceType: String   // document | doc_folder
        var resourceID: String
        var principalType: String  // user | org
        var principalID: String
        var role: String
        var grantedBy: String
        var createdAt: Date
    }

    struct Invite { var id: String; var resourceType: String; var resourceID: String; var email: String; var role: String; var createdAt: Date }

    struct Link {
        var id: String
        var resourceType: String
        var resourceID: String
        var role: String
        var token: String
        var password: String?
        var expiresAt: Date?
        var revokedAt: Date?
        var createdAt: Date
    }

    var seeded = false
    var docs: [String: Doc] = [:]
    var folders: [String: Folder] = [:]
    var comments: [Comment] = []
    var versions: [Version] = []
    var grants: [Grant] = []
    var invites: [Invite] = []
    var links: [Link] = []
    /// "user>resource" → mode.
    var watches: [String: String] = [:]

    static let defaultTemplates: [(String, String)] = [
        ("Recipe", "# Recipe\n\n## Ingredients\n\n- \n\n## Method\n\n1. "),
        ("Meeting Notes", "# Meeting notes\n\n**Date:** \n\n## Attendees\n\n- \n\n## Notes\n\n## Actions\n\n- [ ] "),
        ("Release Notes", "# Release notes\n\n## New\n\n- \n\n## Fixed\n\n- "),
        ("Decision Record", "# Decision\n\n## Context\n\n## Decision\n\n## Consequences"),
        ("Retrospective", "# Retrospective\n\n## Went well\n\n- \n\n## To improve\n\n- "),
    ]
}

extension MockInterlinedList {
    /// The document store, seeded the first time anything touches documents. Call under `state.lock`.
    var documentStore: MockDocumentStore {
        if !docs.seeded {
            docs.seeded = true
            seedDocuments()
        }
        return docs
    }

    private func seedDocuments() {
        guard let ada = state.user(handleOrID: "ada")?.id, let grace = state.user(handleOrID: "grace")?.id else { return }
        let projects = addFolder(owner: ada, name: "Projects", parent: nil)
        let engine = addFolder(owner: ada, name: "Engine", parent: projects)
        let templates = addFolder(owner: ada, name: "_templates", parent: nil, isTemplates: true)

        let welcome = addDocument(owner: ada, title: "Welcome to Documents", folder: nil, markdown: """
        # Welcome

        Documents are written in **Markdown**. Select a passage to comment on it.

        - [ ] Try the formatting toolbar
        - [x] Open this document

        [Debugging tip](https://interlinedlist.com/@grace/m/m_1 "il-embed")
        """)
        _ = addDocument(owner: ada, title: "Engine design", folder: engine, markdown: "# Engine design\n\nThe mill and the store.")
        let blogID = "d_0ADABLOG000000000000000000"
        let now = state.now
        docs.docs[blogID] = MockDocumentStore.Doc(
            id: blogID, owner: ada, title: "Notes on the Analytical Engine", folderID: projects, visibility: "public",
            markdown: "# Notes on the Analytical Engine\n\nThe engine weaves algebraic patterns.", slug: "analytical-engine",
            createdAt: now, updatedAt: now,
            blog: ["slug": "analytical-engine", "status": "published", "excerpt": "A first look.", "tags": ["engines"],
                   "published_at": state.iso(now), "publish_at": nil, "hero_url": nil, "hero_alt": nil, "hero_media_id": nil])
        var template = docs.docs[addDocument(owner: ada, title: "Meeting Notes", folder: templates,
                                             markdown: MockDocumentStore.defaultTemplates[1].1)]!
        template.isTemplate = true
        docs.docs[template.id] = template
        let old = addDocument(owner: ada, title: "Old draft", folder: nil, markdown: "Something to throw away.")
        docs.docs[old]?.deleted = true

        let compiler = addDocument(owner: grace, title: "Compiler notes", folder: nil, markdown: "# Compiler notes\n\nA-0 translates symbols.")
        docs.grants.append(.init(id: state.ids.next("sg"), resourceType: "document", resourceID: compiler, principalType: "user",
                                 principalID: ada, role: "editor", grantedBy: grace, createdAt: state.tick()))

        docs.comments.append(.init(id: state.ids.next("dc"), doc: welcome, author: grace, body: "Lovely start!",
                                   quote: "Documents are written in **Markdown**.", createdAt: state.tick()))
        docs.versions.append(.init(id: state.ids.next("dv"), doc: welcome, kind: "named", label: "First draft",
                                   markdown: "# Welcome\n\nFirst draft.", createdBy: ada, createdAt: state.tick()))
    }

    @discardableResult
    func addFolder(owner: String, name: String, parent: String?, isTemplates: Bool = false) -> String {
        let id = state.ids.next("df")
        docs.folders[id] = .init(id: id, owner: owner, name: name, parentID: parent, isTemplates: isTemplates, createdAt: state.tick())
        return id
    }

    @discardableResult
    func addDocument(owner: String, title: String, folder: String?, markdown: String, visibility: String = "private") -> String {
        let id = state.ids.next("d")
        let at = state.tick()
        docs.docs[id] = .init(id: id, owner: owner, title: title, folderID: folder, visibility: visibility, markdown: markdown,
                              createdAt: at, updatedAt: at)
        docs.versions.append(.init(id: state.ids.next("dv"), doc: id, kind: "auto", label: nil, markdown: markdown,
                                   createdBy: owner, createdAt: at))
        return id
    }

    // MARK: Roles

    static let roleOrder = ["none", "viewer", "commenter", "editor", "manager", "owner"]

    static func rank(_ role: String) -> Int { roleOrder.firstIndex(of: role) ?? 0 }

    func grantRole(_ user: String, type: String, id: String) -> String? {
        docs.grants.filter { grant in
            grant.resourceType == type && grant.resourceID == id &&
                (grant.principalType == "user" ? grant.principalID == user : state.orgMembers[grant.principalID]?[user] == "active")
        }.map(\.role).max { Self.rank($0) < Self.rank($1) }
    }

    /// A folder's role for `user`, including grants inherited from parent folders.
    func folderRole(_ user: String, _ folderID: String?) -> String {
        var best = "none"
        var current = folderID
        var guardCount = 0
        while let id = current, let folder = docs.folders[id], guardCount < 16 {
            if folder.owner == user { return "owner" }
            if let role = grantRole(user, type: "doc_folder", id: id), Self.rank(role) > Self.rank(best) { best = role }
            current = folder.parentID
            guardCount += 1
        }
        return best
    }

    func role(_ user: String, _ doc: MockDocumentStore.Doc) -> String {
        if doc.owner == user { return "owner" }
        var best = folderRole(user, doc.folderID)
        if let role = grantRole(user, type: "document", id: doc.id), Self.rank(role) > Self.rank(best) { best = role }
        if best == "none" {
            if doc.visibility == "public" || doc.visibility == "link" { return "viewer" }
            if doc.visibility == "org", let org = doc.orgID, state.orgMembers[org]?[user] == "active" { return "viewer" }
        }
        return best
    }

    func isShared(with user: String, _ doc: MockDocumentStore.Doc) -> Bool {
        doc.owner != user && (grantRole(user, type: "document", id: doc.id) != nil || folderRole(user, doc.folderID) != "none")
    }

    // MARK: JSON

    func documentJSON(_ doc: MockDocumentStore.Doc, viewer: String, markdown: Bool) -> JSONValue {
        let owner = state.users[doc.owner]
        let handle = owner?.handle ?? "unknown"
        var json: [String: JSONValue] = [
            "id": .string(doc.id), "owner_id": .string(doc.owner), "org_id": .optional(doc.orgID), "folder_id": .optional(doc.folderID),
            "title": .string(doc.title), "slug": .optional(doc.slug), "path": .string(folderPath(doc.folderID)),
            "visibility": .string(doc.visibility), "version": .number(Double(doc.version)),
            "content_hash": .string(String(doc.markdown.hashValue, radix: 16)),
            "word_count": .number(Double(doc.markdown.split { $0.isWhitespace }.count)),
            "is_template": .bool(doc.isTemplate), "blog": doc.blog.map(JSONValue.object) ?? .null,
            "route": .string(doc.visibility == "public" && doc.slug != nil ? "/@\(handle)/docs/\(doc.slug!)" : "/docs/\(doc.id)"),
            "created_at": state.iso(doc.createdAt), "updated_at": state.iso(doc.updatedAt),
            "owner_handle": .string(handle), "my_role": .string(role(viewer, doc)),
            "owner": state.authorJSON(doc.owner),
            "watching": .bool(docs.watches["\(viewer)>\(doc.id)"] != nil),
            "tags": [], "backlink_count": 0,
        ]
        if markdown {
            json["markdown"] = .string(doc.markdown)
            #if IL_YRS
            json["schema_version"] = .string(yjs.schemaVersions[doc.id] ?? MockYjsStore.schemaVersion)
            #else
            json["schema_version"] = "1"
            #endif
        }
        return .object(json)
    }

    func folderPath(_ folderID: String?) -> String {
        var names: [String] = []
        var current = folderID
        while let id = current, let folder = docs.folders[id], names.count < 16 {
            names.insert(folder.name, at: 0)
            current = folder.parentID
        }
        return "/" + names.joined(separator: "/")
    }

    func folderJSON(_ folder: MockDocumentStore.Folder) -> JSONValue {
        ["id": .string(folder.id), "owner_id": .string(folder.owner), "parent_id": .optional(folder.parentID),
         "name": .string(folder.name), "position": nil, "created_at": state.iso(folder.createdAt),
         "updated_at": state.iso(folder.createdAt), "is_templates": .bool(folder.isTemplates)]
    }

    func commentJSON(_ comment: MockDocumentStore.Comment) -> JSONValue {
        ["id": .string(comment.id), "parent_id": .optional(comment.parentID), "body": .string(comment.body),
         "author": state.authorJSON(comment.author), "created_at": state.iso(comment.createdAt),
         "edited_at": state.iso(comment.editedAt), "resolved_at": state.iso(comment.resolvedAt),
         "anchor": comment.quote.map { ["quote": .string($0)] } ?? .null]
    }

    func versionJSON(_ version: MockDocumentStore.Version, markdown: Bool) -> JSONValue {
        var json: [String: JSONValue] = [
            "id": .string(version.id), "document_id": .string(version.doc), "label": .optional(version.label),
            "kind": .string(version.kind), "created_by": .optional(version.createdBy), "created_at": state.iso(version.createdAt),
            "snapshot_key": .string("snapshots/\(version.id)"), "has_content": true,
        ]
        if markdown { json["markdown"] = .string(version.markdown) }
        return .object(json)
    }

    func grantJSON(_ grant: MockDocumentStore.Grant) -> JSONValue {
        let principal: JSONValue
        if grant.principalType == "org" {
            principal = ["display_name": .string(state.orgs[grant.principalID]?.name ?? "Organization"), "avatar_url": nil]
        } else {
            let user = state.users[grant.principalID]
            principal = ["display_name": .string(user?.displayName ?? ""), "handle": .string(user?.handle ?? ""), "avatar_url": nil]
        }
        return ["id": .string(grant.id), "resource_type": .string(grant.resourceType), "resource_id": .string(grant.resourceID),
                "principal_type": .string(grant.principalType), "principal_id": .string(grant.principalID),
                "role": .string(grant.role), "granted_by": .string(grant.grantedBy), "expires_at": nil,
                "created_at": state.iso(grant.createdAt), "principal": principal, "inherited_from": nil]
    }

    func inviteJSON(_ invite: MockDocumentStore.Invite) -> JSONValue {
        ["id": .string(invite.id), "email": .string(invite.email), "role": .string(invite.role), "expires_at": nil,
         "created_at": state.iso(invite.createdAt)]
    }

    func linkJSON(_ link: MockDocumentStore.Link, includeToken: Bool) -> JSONValue {
        var json: [String: JSONValue] = [
            "id": .string(link.id), "role": .string(link.role), "requires_sign_in": false, "has_password": .bool(link.password != nil),
            "expires_at": state.iso(link.expiresAt), "revoked_at": state.iso(link.revokedAt), "last_used_at": nil,
            "created_at": state.iso(link.createdAt),
        ]
        if includeToken {
            json["token"] = .string(link.token)
            json["url"] = .string("https://interlinedlist.com/s/\(link.token)")
        }
        return .object(json)
    }

    // MARK: Test hooks

    /// Simulates someone editing a document live on the website: the content changes without a
    /// version bump (Yjs updates don't bump `version`) and `doc.update` arrives from their id.
    public func simulateLiveEdit(documentID: String, byHandle handle: String, markdown: String) {
        let actor: String? = state.lock.withLock {
            guard let user = state.user(handleOrID: handle), documentStore.docs[documentID] != nil else { return nil }
            docs.docs[documentID]?.markdown = markdown
            docs.docs[documentID]?.updatedAt = state.tick()
            return user.id
        }
        guard let actor else { return }
        realtime.emit(channel: "doc/\(documentID)", type: "doc.update",
                      data: ["update": "AAA=", "watermark": "42", "prev_watermark": "41", "actor": .string(actor)])
    }

    /// Simulates a content write from another app (`PUT /content`): bumps the version.
    public func simulateContentWrite(documentID: String, markdown: String) {
        state.lock.withLock {
            guard documentStore.docs[documentID] != nil else { return }
            docs.docs[documentID]?.markdown = markdown
            docs.docs[documentID]?.version += 1
        }
    }

    /// The ID of a seeded document by title (for tests).
    public func documentID(titled title: String) -> String? {
        state.lock.withLock { documentStore.docs.values.first { $0.title == title }?.id }
    }
}
