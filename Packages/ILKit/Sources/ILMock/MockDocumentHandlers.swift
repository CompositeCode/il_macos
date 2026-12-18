import Foundation
import ILCore

extension MockInterlinedList {
    /// Routes for this feature area; return nil for operations it doesn't handle. Runs under `state.lock`.
    func handleDocuments(_ call: MockCall, me: String) -> MockReply? {
        let isDocs = call.segments.count > 1 && (call.segments[1] == "documents" || call.segments[1] == "doc-folders")
        let isSharedLink = call.segments.count > 1 && call.segments[1] == "shared"
        guard isDocs || isSharedLink else { return nil }
        let store = documentStore
        switch call.operationID {
        // Browser
        case "getDocuments": return listDocuments(call, me: me)
        case "getDocumentsTree":
            let folders = store.folders.values.filter { folderRole(me, $0.id) != "none" }.sorted { $0.name < $1.name }
            let documents = store.docs.values.filter { !$0.deleted && role(me, $0) != "none" && ($0.owner == me || isShared(with: me, $0)) }
                .sorted { $0.title < $1.title }
            return .ok(["folders": .array(folders.map(folderJSON)), "documents": .array(documents.map { doc in
                ["id": .string(doc.id), "title": .string(doc.title), "folder_id": .optional(doc.folderID),
                 "is_template": .bool(doc.isTemplate), "updated_at": state.iso(doc.updatedAt), "visibility": .string(doc.visibility)]
            })])

        // Creating
        case "postDocuments":
            guard let title = call.string("title"), !title.isEmpty, title.count <= 200 else {
                return .error(422, "validation_failed", "Give the document a title (up to 200 characters).")
            }
            if let limit = freeLimitReached(me) { return limit }
            if let folder = call.string("folder_id"), folderRole(me, folder) == "none" { return .notFound }
            let id = addDocument(owner: me, title: title, folder: call.string("folder_id"), markdown: call.string("markdown") ?? "",
                                 visibility: call.string("visibility") ?? "private")
            docs.docs[id]?.orgID = call.string("org_id")
            if docs.folders[call.string("folder_id") ?? ""]?.isTemplates == true { docs.docs[id]?.isTemplate = true }
            return documentReply(docs.docs[id]!, me: me, status: 201)
        case "postDocumentsFromTemplate":
            guard let templateID = call.string("template_id"), let template = store.docs[templateID],
                  role(me, template) != "none" else { return .notFound }
            if let limit = freeLimitReached(me) { return limit }
            let title = call.string("title") ?? template.title
            let id = addDocument(owner: me, title: title, folder: call.string("folder_id"), markdown: template.markdown,
                                 visibility: call.string("visibility") ?? "private")
            return documentReply(docs.docs[id]!, me: me, status: 201)
        case "getDocumentsTemplates":
            let templates = store.docs.values.filter { $0.isTemplate && !$0.deleted && $0.owner == me }.sorted { $0.title < $1.title }
            return .ok(["data": .array(templates.map { documentJSON($0, viewer: me, markdown: false) })])
        case "postDocumentsTemplatesSeedDefaults":
            let folder = store.folders.values.first { $0.owner == me && $0.isTemplates }?.id
                ?? addFolder(owner: me, name: "_templates", parent: nil, isTemplates: true)
            var created: [String] = []
            for (title, markdown) in MockDocumentStore.defaultTemplates
            where !docs.docs.values.contains(where: { $0.owner == me && $0.isTemplate && $0.title == title && !$0.deleted }) {
                let id = addDocument(owner: me, title: title, folder: folder, markdown: markdown)
                docs.docs[id]?.isTemplate = true
                created.append(title)
            }
            return MockReply(status: created.isEmpty ? 200 : 201, body: ["created": .array(created.map(JSONValue.string))])

        // One document
        case "getDocumentsId":
            guard let doc = readable(call, me: me) else { return .notFound }
            return documentReply(doc, me: me, status: 200)
        case "patchDocumentsId":
            guard var doc = readable(call, me: me) else { return .notFound }
            guard Self.rank(role(me, doc)) >= Self.rank("manager") else { return forbidden("Only managers can change this.") }
            let body = call.body?.objectValue ?? [:]
            if let title = body["title"]?.stringValue {
                guard !title.isEmpty, title.count <= 200 else { return .error(422, "validation_failed", "Titles are 1–200 characters.") }
                doc.title = title
            }
            if let slug = body["slug"] {
                if let value = slug.stringValue, !PublishRequest.isValidSlug(value) {
                    return .error(422, "validation_failed", "That address isn't valid.")
                }
                doc.slug = slug.stringValue
            }
            if let folder = body["folder_id"] {
                if let id = folder.stringValue, folderRole(me, id) == "none" { return .notFound }
                doc.folderID = folder.stringValue
            }
            if let visibility = body["visibility"]?.stringValue {
                if visibility == "org" && (body["org_id"]?.stringValue ?? doc.orgID) == nil {
                    return .error(422, "validation_failed", "Choose an organization.")
                }
                doc.visibility = visibility
            }
            if let org = body["org_id"] { doc.orgID = org.stringValue }
            doc.updatedAt = state.tick()
            docs.docs[doc.id] = doc
            return .ok(documentJSON(doc, viewer: me, markdown: false))
        case "putDocumentsIdContent": return putContent(call, me: me)
        #if IL_YRS
        // Collaborative editing (Yjs): spec 7.3 save path.
        case "getDocumentsIdState": return yjsState(call, me: me)
        case "postDocumentsIdUpdates": return yjsUpdate(call, me: me)
        #endif
        case "deleteDocumentsId":
            guard let doc = readable(call, me: me) else { return .notFound }
            guard doc.owner == me else { return forbidden("Only the owner can delete this document.") }
            docs.docs[doc.id]?.deleted = true
            return .noContent
        case "postDocumentsIdRestore":
            guard let id = call.segment(after: "documents"), let doc = store.docs[id], doc.owner == me, doc.deleted else { return .notFound }
            if let limit = freeLimitReached(me) { return limit }
            docs.docs[id]?.deleted = false
            return .ok(documentJSON(docs.docs[id]!, viewer: me, markdown: false))
        case "getDocumentsIdExport":
            guard let doc = readable(call, me: me) else { return .notFound }
            switch call.query["format"] ?? "md" {
            case "pdf": return exportJob(me: me)
            case "html":
                var reply = MockReply(status: 200, body: nil)
                reply.text = "<html><body><h1>\(doc.title)</h1><pre>\(doc.markdown)</pre></body></html>"
                reply.contentType = "text/html; charset=utf-8"
                return reply
            default:
                var reply = MockReply(status: 200, body: nil)
                reply.text = doc.markdown
                reply.contentType = "text/markdown; charset=utf-8"
                reply.headers["Content-Disposition"] = "attachment; filename=\"\(doc.title).md\""
                return reply
            }

        // Comments
        case "getDocumentsIdComments":
            guard let doc = readable(call, me: me) else { return .notFound }
            let includeResolved = call.query["include_resolved"] == "true"
            let list = store.comments.filter { $0.doc == doc.id && (includeResolved || $0.resolvedAt == nil) }
            return .ok(["data": .array(list.map(commentJSON))])
        case "postDocumentsIdComments":
            guard let doc = readable(call, me: me) else { return .notFound }
            guard Self.rank(role(me, doc)) >= Self.rank("commenter") else { return forbidden("You can't comment on this document.") }
            guard let body = call.string("body"), !body.isEmpty, body.count <= 5000 else {
                return .error(422, "validation_failed", "Comments are 1–5,000 characters.")
            }
            let quote = call.body?["anchor"]?["quote"]?.stringValue
            if let quote, quote.count > 500 { return .error(422, "validation_failed", "Quotes are up to 500 characters.") }
            let comment = MockDocumentStore.Comment(id: state.ids.next("dc"), doc: doc.id, author: me, parentID: call.string("parent_id"),
                                                    body: body, quote: quote, createdAt: state.tick())
            docs.comments.append(comment)
            return .created(commentJSON(comment))
        case "patchDocumentsIdCommentsCid":
            guard readable(call, me: me) != nil, let index = commentIndex(call) else { return .notFound }
            guard docs.comments[index].author == me else { return forbidden("You can only edit your own comments.") }
            docs.comments[index].body = call.string("body") ?? docs.comments[index].body
            docs.comments[index].editedAt = state.tick()
            return .ok(commentJSON(docs.comments[index]))
        case "deleteDocumentsIdCommentsCid":
            guard let doc = readable(call, me: me), let index = commentIndex(call) else { return .notFound }
            guard docs.comments[index].author == me || Self.rank(role(me, doc)) >= Self.rank("manager") else {
                return forbidden("Only the author or a manager can delete this comment.")
            }
            let id = docs.comments[index].id
            docs.comments.removeAll { $0.id == id || $0.parentID == id }
            return .noContent
        case "postDocumentsIdCommentsCidResolve":
            guard let doc = readable(call, me: me), let index = commentIndex(call) else { return .notFound }
            guard Self.rank(role(me, doc)) >= Self.rank("commenter") else { return forbidden("You can't resolve comments here.") }
            let resolved = call.body?["resolved"]?.boolValue ?? true
            docs.comments[index].resolvedAt = resolved ? state.tick() : nil
            return .ok(["id": .string(docs.comments[index].id), "resolved_at": state.iso(docs.comments[index].resolvedAt)])

        // Versions
        case "getDocumentsIdVersions":
            guard let doc = readable(call, me: me) else { return .notFound }
            let list = store.versions.filter { $0.doc == doc.id }.sorted { $0.createdAt > $1.createdAt }
            return .ok(["data": .array(list.map { versionJSON($0, markdown: false) })])
        case "postDocumentsIdVersions":
            guard let doc = readable(call, me: me) else { return .notFound }
            guard Self.rank(role(me, doc)) >= Self.rank("editor") else { return forbidden("Only editors can save versions.") }
            let version = MockDocumentStore.Version(id: state.ids.next("dv"), doc: doc.id, kind: "named", label: call.string("label"),
                                                    markdown: doc.markdown, createdBy: me, createdAt: state.tick())
            docs.versions.append(version)
            return MockReply.created(versionJSON(version, markdown: false))
                .with(event: "doc.version_created", on: "doc/\(doc.id)",
                      data: ["document_id": .string(doc.id), "version_id": .string(version.id), "kind": "named"])
        case "getDocumentsIdVersionsVid":
            guard let doc = readable(call, me: me), let vid = call.segment(after: "versions"),
                  let version = store.versions.first(where: { $0.id == vid && $0.doc == doc.id }) else { return .notFound }
            return .ok(versionJSON(version, markdown: true))
        case "postDocumentsIdVersionsVidRestore":
            guard let doc = readable(call, me: me), let vid = call.segment(after: "versions"),
                  let version = store.versions.first(where: { $0.id == vid && $0.doc == doc.id }) else { return .notFound }
            guard Self.rank(role(me, doc)) >= Self.rank("editor") else { return forbidden("Only editors can restore versions.") }
            let changed = doc.markdown != version.markdown
            var liveUpdate: (update: Data, watermark: Int, previous: Int)?
            if changed {
                #if IL_YRS
                liveUpdate = yjsImportMarkdown(doc.id, version.markdown)
                #endif
                docs.docs[doc.id]?.markdown = version.markdown
                docs.docs[doc.id]?.version += 1
                docs.docs[doc.id]?.updatedAt = state.tick()
            }
            let snapshot = MockDocumentStore.Version(id: state.ids.next("dv"), doc: doc.id, kind: "auto", label: "Restored \(version.label ?? "version")",
                                                     markdown: version.markdown, createdBy: me, createdAt: state.tick())
            docs.versions.append(snapshot)
            var reply = MockReply.ok(["status": "restored", "version_id": .string(version.id), "changed": .bool(changed),
                                      "version": .number(Double(docs.docs[doc.id]!.version))])
                .with(event: "doc.version_created", on: "doc/\(doc.id)",
                      data: ["document_id": .string(doc.id), "version_id": .string(snapshot.id), "kind": "restore"])
            if let live = liveUpdate {
                // A server-side rewrite (actor null): open Yjs editors merge it like any update.
                reply = reply.with(event: "doc.update", on: "doc/\(doc.id)",
                                   data: ["update": .string(live.update.base64EncodedString()), "watermark": .string("\(live.watermark)"),
                                          "prev_watermark": .string("\(live.previous)"), "actor": nil])
            } else if changed {
                reply = reply.with(event: "doc.update", on: "doc/\(doc.id)",
                                   data: ["update": "AAA=", "watermark": "50", "prev_watermark": "49", "actor": nil])
            }
            return reply

        // Folders
        case "getDocFolders":
            let list = store.folders.values.filter { folderRole(me, $0.id) != "none" }.sorted { $0.name < $1.name }
            return .ok(["data": .array(list.map(folderJSON))])
        case "postDocFolders":
            guard let name = call.string("name"), DocumentService.validFolderName(name) else {
                return .error(422, "validation_failed", "Folder names are 1–80 characters.")
            }
            let parent = call.string("parent_id")
            if let parent, Self.rank(folderRole(me, parent)) < Self.rank("editor") { return .notFound }
            let id = addFolder(owner: me, name: name, parent: parent, isTemplates: call.body?["is_templates"]?.boolValue ?? false)
            return .created(folderJSON(docs.folders[id]!))
        case "patchDocFoldersId":
            guard let id = call.segment(after: "doc-folders"), var folder = store.folders[id], folderRole(me, id) != "none" else { return .notFound }
            guard Self.rank(folderRole(me, id)) >= Self.rank("manager") else { return forbidden("Only managers can change this folder.") }
            if let name = call.string("name") {
                guard DocumentService.validFolderName(name) else { return .error(422, "validation_failed", "Folder names are 1–80 characters.") }
                folder.name = name
            }
            if let parent = call.body?["parent_id"] {
                if let target = parent.stringValue {
                    var cursor: String? = target
                    while let current = cursor {
                        if current == id { return .error(422, "validation_failed", "A folder can't move into itself.") }
                        cursor = docs.folders[current]?.parentID
                    }
                }
                folder.parentID = parent.stringValue
            }
            docs.folders[id] = folder
            return .ok(folderJSON(folder))
        case "deleteDocFoldersId":
            guard let id = call.segment(after: "doc-folders"), let folder = store.folders[id] else { return .notFound }
            guard folder.owner == me else { return forbidden("Only the owner can delete this folder.") }
            for doc in docs.docs.values where doc.folderID == id { docs.docs[doc.id]?.folderID = folder.parentID }
            for child in docs.folders.values where child.parentID == id { docs.folders[child.id]?.parentID = folder.parentID }
            docs.folders[id] = nil
            return .noContent
        case "postDocFoldersIdExport":
            guard let id = call.segment(after: "doc-folders"), store.folders[id] != nil, folderRole(me, id) != "none" else { return .notFound }
            return exportJob(me: me)

        // Publishing
        case "postDocumentsIdPublish":
            guard let doc = readable(call, me: me) else { return .notFound }
            guard doc.owner == me else { return forbidden("Only the owner can publish this document.") }
            guard state.users[me]?.emailVerified == true else { return .error(403, "email_unverified", "Verify your email address to publish.") }
            let slug = call.string("slug") ?? doc.slug ?? PublishRequest.slug(from: doc.title)
            guard PublishRequest.isValidSlug(slug) else { return .error(422, "validation_failed", "That address isn't valid.") }
            if docs.docs.values.contains(where: { $0.owner == me && $0.id != doc.id && $0.blog?["slug"]?.stringValue == slug }) {
                return .error(409, "slug_taken", "You already have a post at that address.")
            }
            let tags = call.body?["tags"]?.arrayValue ?? []
            guard tags.count <= 10 else { return .error(422, "validation_failed", "Use at most 10 tags.") }
            if let excerpt = call.string("excerpt"), excerpt.count > 500 { return .error(422, "validation_failed", "Excerpts are up to 500 characters.") }
            let publishAt = call.string("publish_at")
            let scheduled = publishAt.flatMap(ISO8601.date).map { $0 > state.now } ?? false
            let heroID = call.string("hero_media_id")
            var blog: [String: JSONValue] = [
                "slug": .string(slug), "status": scheduled ? "scheduled" : "published",
                "excerpt": call.body?["excerpt"] ?? .null, "tags": .array(tags),
                "publish_at": .optional(publishAt), "published_at": scheduled ? nil : (doc.blog?["published_at"] ?? state.iso(state.now)),
                "hero_media_id": .optional(heroID),
                "hero_url": heroID.map { .string("https://mock-media.invalid/\($0)") } ?? .null,
                "hero_alt": heroID.flatMap { misc.media[$0]?.alt }.map(JSONValue.string) ?? .null,
            ]
            blog["announce"] = call.body?["announce"] ?? .null
            docs.docs[doc.id]?.blog = blog
            docs.docs[doc.id]?.slug = slug
            docs.docs[doc.id]?.visibility = "public"
            if call.body?["announce"] != nil, !scheduled {
                let text = call.body?["announce"]?["text"]?.stringValue ?? "New post: \(doc.title)"
                state.post(by: me, text)
            }
            return .ok(documentJSON(docs.docs[doc.id]!, viewer: me, markdown: false))
        case "deleteDocumentsIdPublish":
            guard let doc = readable(call, me: me) else { return .notFound }
            guard doc.owner == me else { return forbidden("Only the owner can unpublish this document.") }
            docs.docs[doc.id]?.blog = nil
            return .noContent

        // Shared links
        case "getSharedToken", "postSharedTokenClaim":
            guard let token = call.segment(after: "shared"),
                  let link = store.links.first(where: { $0.token == token && $0.revokedAt == nil }) else { return .notFound }
            if let password = link.password, call.headers["x-share-password"] != password {
                return .error(403, "share_password_required", "This link needs a password.")
            }
            let title = link.resourceType == "document" ? store.docs[link.resourceID]?.title : store.folders[link.resourceID]?.name
            if call.operationID == "postSharedTokenClaim" {
                if !docs.grants.contains(where: { $0.resourceID == link.resourceID && $0.principalID == me }) {
                    docs.grants.append(.init(id: state.ids.next("sg"), resourceType: link.resourceType, resourceID: link.resourceID,
                                             principalType: "user", principalID: me, role: link.role, grantedBy: me, createdAt: state.tick()))
                }
                return .ok(["resource_type": .string(link.resourceType), "resource_id": .string(link.resourceID),
                            "role": .string(link.role), "route": .string("/docs/\(link.resourceID)")])
            }
            return .ok(["requires_sign_in": false, "resource_type": .string(link.resourceType), "resource_id": .string(link.resourceID),
                        "role": .string(link.role), "route": .string("/docs/\(link.resourceID)"), "share_token_header": "X-Share-Token",
                        "title": .string(title ?? "")])

        default:
            return sharing(call, me: me)
        }
    }

    // MARK: - Helpers

    private func forbidden(_ message: String) -> MockReply { .error(403, "forbidden", message) }

    private func documentReply(_ doc: MockDocumentStore.Doc, me: String, status: Int) -> MockReply {
        var reply = MockReply(status: status, body: documentJSON(doc, viewer: me, markdown: true))
        reply.headers["ETag"] = "W/\"\(doc.version)\""
        return reply
    }

    /// A non-deleted document `me` can at least view (owners also see their trash).
    private func readable(_ call: MockCall, me: String) -> MockDocumentStore.Doc? {
        guard let id = call.segment(after: "documents"), let doc = docs.docs[id] else { return nil }
        if doc.deleted && doc.owner != me { return nil }
        return role(me, doc) == "none" ? nil : doc
    }

    private func commentIndex(_ call: MockCall) -> Int? {
        guard let cid = call.segment(after: "comments") else { return nil }
        return docs.comments.firstIndex { $0.id == cid }
    }

    private func freeLimitReached(_ me: String) -> MockReply? {
        guard state.users[me]?.plan != "standard" else { return nil }
        let owned = docs.docs.values.filter { $0.owner == me && !$0.deleted && !$0.isTemplate }.count
        guard owned >= 5 else { return nil }
        return .error(403, "limit_reached", "The Free plan includes 5 documents. Upgrade to Standard for more.")
    }

    private func listDocuments(_ call: MockCall, me: String) -> MockReply {
        let scope = call.query["scope"] ?? "mine"
        let folder = call.query["folder_id"]
        let query = call.query["q"]?.lowercased() ?? ""
        let matches = docs.docs.values.filter { doc in
            switch scope {
            case "trash": guard doc.owner == me && doc.deleted else { return false }
            case "shared": guard !doc.deleted && isShared(with: me, doc) else { return false }
            case "watching": guard !doc.deleted && docs.watches["\(me)>\(doc.id)"] != nil else { return false }
            case "all": guard !doc.deleted && (doc.owner == me || isShared(with: me, doc)) else { return false }
            default:
                guard doc.owner == me && !doc.deleted else { return false }
                if folder == nil && doc.isTemplate { return false }
            }
            if let folder, doc.folderID != folder { return false }
            if !query.isEmpty && !doc.title.lowercased().contains(query) && !doc.markdown.lowercased().contains(query) { return false }
            return true
        }.sorted { $0.updatedAt > $1.updatedAt }
        return .ok(state.page(matches.map { documentJSON($0, viewer: me, markdown: false) },
                              cursor: call.query["cursor"], limit: call.int("limit") ?? 30))
    }

    private func putContent(_ call: MockCall, me: String) -> MockReply {
        guard let doc = readable(call, me: me) else { return .notFound }
        guard Self.rank(role(me, doc)) >= Self.rank("editor") else { return forbidden("You can view this document but not edit it.") }
        guard let ifMatch = call.headers["if-match"], !ifMatch.isEmpty else {
            return MockReply(status: 428, body: ["error": ["code": "precondition_required", "message": "Send If-Match with the document version.",
                                                           "details": ["current_version": .number(Double(doc.version))]]])
        }
        if ifMatch != "*" {
            let digits = ifMatch.filter(\.isNumber)
            guard let version = Int(digits) else { return .error(400, "invalid_if_match", "If-Match must be the document ETag.") }
            guard version == doc.version else {
                return MockReply(status: 409, body: ["error": ["code": "version_conflict", "message": "This document changed since you loaded it.",
                                                               "details": ["current_version": .number(Double(doc.version))]]])
            }
        }
        guard let markdown = call.string("markdown") else { return .error(422, "validation_failed", "Send the markdown.") }
        guard markdown.utf8.count <= DocumentService.maxBytes else { return .error(413, "payload_too_large", "Documents are up to 2 MB.") }
        var reply: MockReply
        if markdown != doc.markdown {
            #if IL_YRS
            yjsImportMarkdown(doc.id, markdown)
            #endif
            docs.docs[doc.id]?.markdown = markdown
            docs.docs[doc.id]?.version += 1
            docs.docs[doc.id]?.updatedAt = state.tick()
            reply = documentReply(docs.docs[doc.id]!, me: me, status: 200)
            reply = reply.with(event: "doc.update", on: "doc/\(doc.id)",
                               data: ["update": "AAA=", "watermark": "43", "prev_watermark": "42", "actor": .string(me)])
        } else {
            reply = documentReply(doc, me: me, status: 200)
        }
        return reply
    }

    #if IL_YRS
    // MARK: - Yjs (`/state`, `/updates`)

    private func yjsState(_ call: MockCall, me: String) -> MockReply {
        guard let doc = readable(call, me: me) else { return .notFound }
        guard let state = yjsEncodedState(doc.id) else {
            return .error(500, "internal", "Couldn't encode the document state.")
        }
        var reply = MockReply(status: 200, body: nil)
        reply.binary = state
        let watermark = yjs.watermarks[doc.id] ?? 0
        reply.headers["ETag"] = "W/\"\(watermark)\""
        reply.headers["X-Doc-Watermark"] = "\(watermark)"
        return reply
    }

    private func yjsUpdate(_ call: MockCall, me: String) -> MockReply {
        guard let doc = readable(call, me: me) else { return .notFound }
        guard Self.rank(role(me, doc)) >= Self.rank("editor") else { return forbidden("You can view this document but not edit it.") }
        guard call.rawBody.count <= MockYjsStore.maxUpdateBytes else {
            return .error(413, "payload_too_large", "Updates are up to 256 KB.")
        }
        yjs.received.append((doc.id, call.rawBody))
        guard !call.rawBody.isEmpty, yjsApply(doc.id, call.rawBody) else {
            return MockReply(status: 422, body: ["error": ["code": "validation_failed", "message": "That isn't a Yjs update.",
                                                           "details": ["fields": [["field": "body", "code": "invalid_yjs_update"]]]]])
        }
        let (watermark, previous) = yjsStored(doc.id)
        var reply = MockReply.ok(["watermark": .string("\(watermark)"), "prev_watermark": .string("\(previous)")])
        reply.headers["ETag"] = "W/\"\(watermark)\""
        return reply.with(event: "doc.update", on: "doc/\(doc.id)", data: [
            "update": .string(call.rawBody.base64EncodedString()), "watermark": .string("\(watermark)"),
            "prev_watermark": .string("\(previous)"), "actor": .string(me),
        ])
    }

    #endif

    private func exportJob(me: String) -> MockReply {
        let job = MockAccountStore.Job(id: state.ids.next("ex"), created: state.now, isExport: true)
        account.jobs[me, default: []].append(job)
        return MockReply(status: 202, body: ["export_id": .string(job.id), "status": "queued"])
            .with(event: "export.ready", data: ["export_id": .string(job.id), "url": .string("https://mock-exports.invalid/\(job.id).zip"),
                                                "expires_at": state.iso(state.now.addingTimeInterval(86_400)), "bytes": 2048])
    }

    // MARK: - Sharing (documents and doc-folders)

    /// Sharing sub-resources of documents, doc folders, lists and list folders.
    func sharing(_ call: MockCall, me: String) -> MockReply? {
        let isFolder = call.segments[1] == "doc-folders"
        var type = isFolder ? "doc_folder" : "document"
        // Only the sharing sub-resources; `/state`, `/updates` and the rest belong to other handlers.
        guard call.segments.count > 3, ["access", "grants", "invites", "links", "watch"].contains(call.segments[3]),
              let id = call.segment(after: call.segments[1]) else { return nil }
        let myRole: String
        let owner: String
        let visibility: String
        if call.segments[1] == "lists" || call.segments[1] == "list-folders" {
            guard let resource = listShareResource(call.segments[1], id, me: me) else { return .notFound }
            (type, myRole, owner, visibility) = resource
        } else if isFolder {
            guard let folder = docs.folders[id] else { return .notFound }
            myRole = folderRole(me, id)
            owner = folder.owner
            visibility = "private"
        } else {
            guard let doc = readable(call, me: me) else { return .notFound }
            myRole = role(me, doc)
            owner = doc.owner
            visibility = doc.visibility
        }
        guard myRole != "none" else { return .notFound }
        let canManage = Self.rank(myRole) >= Self.rank("manager")
        let action = call.segments[3]
        let sub = call.segments.count > 4 ? call.segments[4] : nil
        let ceiling = min(Self.rank(myRole), Self.rank("manager"))

        switch (call.method, action) {
        case (.get, "access"):
            let grants = docs.grants.filter { $0.resourceType == type && $0.resourceID == id }
            let invites = canManage ? docs.invites.filter { $0.resourceType == type && $0.resourceID == id } : []
            let links = canManage ? docs.links.filter { $0.resourceType == type && $0.resourceID == id && $0.revokedAt == nil } : []
            return .ok(["my_role": .string(myRole), "owner_id": .string(owner), "visibility": .string(visibility),
                        "grants": .array(grants.map(grantJSON)), "invites": .array(invites.map(inviteJSON)),
                        "links": .array(links.map { linkJSON($0, includeToken: false) })])
        case (.post, "grants"):
            guard canManage else { return forbidden("Only managers can share this.") }
            let role = call.string("role") ?? "viewer"
            guard Self.rank(role) <= ceiling else { return forbidden("You can share up to your own role.") }
            let principalType = call.string("principal_type") ?? "user"
            let principalID: String
            if principalType == "org" {
                guard let org = call.string("principal_id"), state.orgMembers[org]?[me] == "active" else {
                    return .error(422, "validation_failed", "Share with an organization you belong to.")
                }
                principalID = org
            } else {
                guard let user = (call.string("handle") ?? call.string("principal_id")).flatMap({ state.user(handleOrID: $0) }) else {
                    return .error(422, "validation_failed", "There's no one with that handle.")
                }
                guard user.id != owner else { return .error(422, "validation_failed", "That's the owner.") }
                principalID = user.id
            }
            if let index = docs.grants.firstIndex(where: { $0.resourceID == id && $0.principalID == principalID }) {
                docs.grants[index].role = role
                return .created(grantJSON(docs.grants[index]))
            }
            let grant = MockDocumentStore.Grant(id: state.ids.next("sg"), resourceType: type, resourceID: id, principalType: principalType,
                                                principalID: principalID, role: role, grantedBy: me, createdAt: state.tick())
            docs.grants.append(grant)
            return MockReply.created(grantJSON(grant))
                .with(event: "share.granted", data: ["resource_type": .string(type), "resource_id": .string(id)])
        case (.patch, "grants"):
            guard canManage else { return forbidden("Only managers can change roles.") }
            guard let index = docs.grants.firstIndex(where: { $0.id == sub && $0.resourceID == id }) else { return .notFound }
            if let role = call.string("role") {
                guard Self.rank(role) <= ceiling else { return forbidden("You can share up to your own role.") }
                docs.grants[index].role = role
            }
            return .ok(grantJSON(docs.grants[index]))
        case (.delete, "grants"):
            guard let index = docs.grants.firstIndex(where: { $0.id == sub && $0.resourceID == id }) else { return .notFound }
            guard canManage || docs.grants[index].principalID == me else { return forbidden("Only managers can revoke access.") }
            docs.grants.remove(at: index)
            return .noContent
        case (.post, "invites"):
            guard canManage else { return forbidden("Only managers can invite people.") }
            guard let email = call.string("email"), email.contains("@") else { return .error(422, "validation_failed", "Enter an email address.") }
            let role = call.string("role") ?? "viewer"
            guard Self.rank(role) <= ceiling else { return forbidden("You can share up to your own role.") }
            let invite = MockDocumentStore.Invite(id: state.ids.next("si"), resourceType: type, resourceID: id, email: email, role: role,
                                                  createdAt: state.tick())
            docs.invites.append(invite)
            return .created(inviteJSON(invite))
        case (.delete, "invites"):
            guard canManage else { return forbidden("Only managers can revoke invites.") }
            docs.invites.removeAll { $0.id == sub }
            return .noContent
        case (.post, "links"):
            guard canManage else { return forbidden("Only managers can create links.") }
            let role = call.string("role") ?? "viewer"
            guard ["viewer", "commenter", "editor"].contains(role), Self.rank(role) <= ceiling else {
                return .error(422, "validation_failed", "Links can be viewer, commenter or editor links.")
            }
            let expiry: Date? = switch call.string("expires_at") {
            case "1d": state.now.addingTimeInterval(86_400)
            case "7d": state.now.addingTimeInterval(7 * 86_400)
            case "30d": state.now.addingTimeInterval(30 * 86_400)
            case "never", nil: nil
            case let value?: ISO8601.date(value)
            }
            let link = MockDocumentStore.Link(id: state.ids.next("sl"), resourceType: type, resourceID: id, role: role,
                                              token: "tok_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                                              password: call.string("password"), expiresAt: expiry, createdAt: state.tick())
            docs.links.append(link)
            return .created(linkJSON(link, includeToken: true))
        case (.delete, "links"):
            guard canManage else { return forbidden("Only managers can revoke links.") }
            guard let index = docs.links.firstIndex(where: { $0.id == sub && $0.resourceID == id }) else { return .notFound }
            docs.links[index].revokedAt = state.tick()
            return .noContent
        case (.put, "watch"):
            let mode = call.string("mode") ?? "digest"
            docs.watches["\(me)>\(id)"] = mode
            return .ok(["watching": true, "mode": .string(mode)])
        case (.delete, "watch"):
            docs.watches["\(me)>\(id)"] = nil
            return .noContent
        default:
            return nil
        }
    }
}
