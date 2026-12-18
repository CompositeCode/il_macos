import Foundation
import ILAPI

extension KeyedDecodingContainer {
    /// Dates arrive as generated `Date`s (re-encoded as numbers by `Remap`) or as ISO 8601 strings.
    func flexibleDate(_ key: Key) -> Date? {
        if let date = try? decodeIfPresent(Date.self, forKey: key) { return date }
        return ISO8601.date(try? decodeIfPresent(String.self, forKey: key))
    }
}

/// Roles on shared resources, lowest to highest.
public enum ShareRole: String, CaseIterable, Sendable, Identifiable, Comparable {
    case none, viewer, commenter, editor, manager, owner
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: ShareRole, rhs: ShareRole) -> Bool { lhs.rank < rhs.rank }

    /// Roles someone with `role` can hand out: up to their own, never above manager (7.8).
    public static func assignable(by role: ShareRole) -> [ShareRole] {
        [.viewer, .commenter, .editor, .manager].filter { $0 <= min(role, .manager) || role == .owner }
    }
}

/// A document as the browser and editor show it (`Document`, `DocumentMeta` and list items share one shape).
public struct DocumentItem: Decodable, Identifiable, Hashable, Sendable {
    public struct Owner: Decodable, Hashable, Sendable {
        public var id: String
        public var handle: String
        public var displayName: String
        enum CodingKeys: String, CodingKey { case id, handle, displayName = "display_name" }
    }

    /// Blog-post settings (7.12); `nil` for a document never published.
    public struct Blog: Decodable, Hashable, Sendable {
        public var slug: String
        public var status: String
        public var excerpt: String?
        public var tags: [String]
        public var publishAt: Date?
        public var publishedAt: Date?
        public var heroURL: String?
        public var heroAlt: String?
        public var heroMediaID: String?
        public var announced: Bool

        enum CodingKeys: String, CodingKey {
            case slug, status, excerpt, tags, announce
            case publishAt = "publish_at", publishedAt = "published_at", heroURL = "hero_url", heroAlt = "hero_alt"
            case heroMediaID = "hero_media_id"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
            status = try c.decodeIfPresent(String.self, forKey: .status) ?? "draft"
            excerpt = try c.decodeIfPresent(String.self, forKey: .excerpt)
            tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
            publishAt = c.flexibleDate(.publishAt)
            publishedAt = c.flexibleDate(.publishedAt)
            heroURL = try c.decodeIfPresent(String.self, forKey: .heroURL)
            heroAlt = try c.decodeIfPresent(String.self, forKey: .heroAlt)
            heroMediaID = try c.decodeIfPresent(String.self, forKey: .heroMediaID)
            announced = (try? c.decodeIfPresent(JSONValue.self, forKey: .announce)).flatMap { $0?.isNull == false ? true : nil } ?? false
        }

        public var isPublished: Bool { status == "published" }
        public var isScheduled: Bool { status == "scheduled" }
    }

    public var id: String
    public var title: String
    public var folderID: String?
    public var visibility: String
    public var orgID: String?
    public var ownerID: String
    public var ownerHandle: String?
    public var owner: Owner?
    public var myRole: ShareRole
    public var slug: String?
    public var route: String
    public var path: String
    public var version: Int
    public var createdAt: Date?
    public var updatedAt: Date?
    public var wordCount: Int?
    public var isTemplate: Bool
    public var watching: Bool
    public var blog: Blog?
    /// Present on `GET /documents/{id}` and content writes.
    public var markdown: String?
    public var schemaVersion: String?

    enum CodingKeys: String, CodingKey {
        case id, title, visibility, owner, slug, route, path, version, watching, blog, markdown
        case folderID = "folder_id", orgID = "org_id", ownerID = "owner_id", ownerHandle = "owner_handle", myRole = "my_role"
        case createdAt = "created_at", updatedAt = "updated_at", wordCount = "word_count", isTemplate = "is_template"
        case schemaVersion = "schema_version"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        folderID = try c.decodeIfPresent(String.self, forKey: .folderID)
        visibility = try c.decodeIfPresent(String.self, forKey: .visibility) ?? "private"
        orgID = try c.decodeIfPresent(String.self, forKey: .orgID)
        ownerID = try c.decodeIfPresent(String.self, forKey: .ownerID) ?? ""
        owner = try c.decodeIfPresent(Owner.self, forKey: .owner)
        ownerHandle = try c.decodeIfPresent(String.self, forKey: .ownerHandle) ?? owner?.handle
        myRole = ShareRole(rawValue: try c.decodeIfPresent(String.self, forKey: .myRole) ?? "") ?? .viewer
        slug = try c.decodeIfPresent(String.self, forKey: .slug)
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? "/"
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        createdAt = c.flexibleDate(.createdAt)
        updatedAt = c.flexibleDate(.updatedAt)
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount)
        isTemplate = try c.decodeIfPresent(Bool.self, forKey: .isTemplate) ?? false
        watching = try c.decodeIfPresent(Bool.self, forKey: .watching) ?? false
        blog = try c.decodeIfPresent(Blog.self, forKey: .blog)
        markdown = try c.decodeIfPresent(String.self, forKey: .markdown)
        schemaVersion = try c.decodeIfPresent(String.self, forKey: .schemaVersion)
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(DocumentItem.self, from: value) }

    /// The `If-Match` value for content writes: the document `version` ETag, `W/"<version>"`.
    public var etag: String { "W/\"\(version)\"" }
    public var canEdit: Bool { myRole >= .editor }
    public var canComment: Bool { myRole >= .commenter }
    public var canManage: Bool { myRole >= .manager }
    public var isOwner: Bool { myRole == .owner }
    public var isPublished: Bool { blog?.isPublished == true || blog?.isScheduled == true }
}

public struct DocFolderItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var parentID: String?
    public var ownerID: String
    public var isTemplates: Bool
    public var position: Double?

    enum CodingKeys: String, CodingKey {
        case id, name, position, parentID = "parent_id", ownerID = "owner_id", isTemplates = "is_templates"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        ownerID = try c.decodeIfPresent(String.self, forKey: .ownerID) ?? ""
        isTemplates = try c.decodeIfPresent(Bool.self, forKey: .isTemplates) ?? (name == "_templates")
        position = try c.decodeIfPresent(Double.self, forKey: .position)
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(DocFolderItem.self, from: value) }

    /// `_templates` shows as **Templates** (7.7).
    public var displayName: String { isTemplates ? "Templates" : name }
}

/// The folder tree with light document entries (`GET /v1/documents/tree`).
public struct DocumentTree: Sendable, Hashable {
    public struct Entry: Decodable, Identifiable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var folderID: String?
        public var isTemplate: Bool
        enum CodingKeys: String, CodingKey { case id, title, folderID = "folder_id", isTemplate = "is_template" }
    }

    public var folders: [DocFolderItem]
    public var documents: [Entry]

    public init(folders: [DocFolderItem], documents: [Entry]) {
        self.folders = folders
        self.documents = documents
    }

    public func children(of parent: String?) -> [DocFolderItem] {
        folders.filter { $0.parentID == parent }.sorted { ($0.isTemplates ? 1 : 0, $0.name.lowercased()) < ($1.isTemplates ? 1 : 0, $1.name.lowercased()) }
    }

    public var templatesFolder: DocFolderItem? { folders.first(where: \.isTemplates) }

    public func folder(_ id: String?) -> DocFolderItem? { id.flatMap { id in folders.first { $0.id == id } } }

    /// The folder and every folder below it (a folder can't move into its own subtree).
    public func subtree(of id: String) -> Set<String> {
        var result: Set<String> = [id]
        var queue = [id]
        while let next = queue.popLast() {
            for child in folders where child.parentID == next && !result.contains(child.id) {
                result.insert(child.id)
                queue.append(child.id)
            }
        }
        return result
    }
}

public struct DocCommentItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var parentID: String?
    public var body: String
    public var quote: String?
    public var author: DocumentItem.Owner
    public var createdAt: Date?
    public var editedAt: Date?
    public var resolvedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, body, anchor, author
        case parentID = "parent_id", createdAt = "created_at", editedAt = "edited_at", resolvedAt = "resolved_at"
    }

    struct Anchor: Decodable { var quote: String? }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        quote = (try? c.decodeIfPresent(Anchor.self, forKey: .anchor))??.quote
        author = try c.decode(DocumentItem.Owner.self, forKey: .author)
        createdAt = c.flexibleDate(.createdAt)
        editedAt = c.flexibleDate(.editedAt)
        resolvedAt = c.flexibleDate(.resolvedAt)
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(DocCommentItem.self, from: value) }

    public var isResolved: Bool { resolvedAt != nil }
    public var isEdited: Bool { editedAt != nil }

    /// A quote is stale when the document no longer contains it (7.4).
    public func isStale(in markdown: String) -> Bool {
        guard let quote, !quote.isEmpty else { return false }
        return !markdown.contains(quote)
    }
}

public struct DocVersionItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var label: String?
    public var createdAt: Date?
    public var createdBy: String?
    public var hasContent: Bool
    public var markdown: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, label, markdown, createdAt = "created_at", createdBy = "created_by", hasContent = "has_content"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "auto"
        label = try c.decodeIfPresent(String.self, forKey: .label)
        createdAt = c.flexibleDate(.createdAt)
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        hasContent = try c.decodeIfPresent(Bool.self, forKey: .hasContent) ?? true
        markdown = try c.decodeIfPresent(String.self, forKey: .markdown)
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(DocVersionItem.self, from: value) }

    public var isNamed: Bool { kind == "named" }
    public var displayName: String { label ?? (kind == "named" ? "Named version" : "Automatic snapshot") }
}

public enum DocumentScope: String, CaseIterable, Sendable, Identifiable {
    case mine, shared, watching, trash
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .mine: "My documents"
        case .shared: "Shared with me"
        case .watching: "Watching"
        case .trash: "Trash"
        }
    }
}

public enum DocumentVisibility: String, CaseIterable, Sendable, Identifiable {
    case `private`, link, org, `public`
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .private: "Private"
        case .link: "Anyone with the link"
        case .org: "Organization"
        case .public: "Public"
        }
    }
}

/// What **Publish** / **Update** sends (7.12).
public struct PublishRequest: Sendable, Equatable {
    public var slug: String
    public var excerpt = ""
    /// Comma-separated in the sheet; at most 10.
    public var tags: [String] = []
    /// `nil` publishes now.
    public var publishAt: Date?
    public var heroMediaID: String?
    public var postAnnouncement = false
    public var announcementText = ""
    /// Connected accounts to cross-post the announcement to (only with `postAnnouncement`).
    public var syndicationAccountIDs: [String] = []

    public init(slug: String) { self.slug = slug }

    public static func isValidSlug(_ slug: String) -> Bool {
        slug.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,119}/) != nil
    }

    /// A slug suggestion from a title: lower-case letters, digits and hyphens.
    public static func slug(from title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        var result = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII { result.unicodeScalars.append(scalar) }
            else if !result.hasSuffix("-") && !result.isEmpty { result.append("-") }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return String(result.prefix(120))
    }

    public static func tags(from text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The first problem to show beside **Publish**, or `nil` when the request can be sent.
    public var validationMessage: String? {
        if !Self.isValidSlug(slug) { return "Use lower-case letters, digits and hyphens, starting with a letter or digit (up to 120)." }
        if excerpt.count > 500 { return "Keep the excerpt to 500 characters." }
        if tags.count > 10 { return "Use at most 10 tags." }
        if tags.contains(where: { $0.count > 64 }) { return "Keep each tag to 64 characters." }
        if postAnnouncement && announcementText.count > 1000 { return "Keep the announcement to 1,000 characters." }
        return nil
    }

    typealias Body = Operations.PostDocumentsIdPublish.Input.Body.JsonPayload

    var body: Body {
        var announce: Body.AnnouncePayload?
        if postAnnouncement {
            let targets = syndicationAccountIDs.map { Body.AnnouncePayload.SyndicationPayload.TargetsPayloadPayload(accountId: $0) }
            announce = .init(syndication: targets.isEmpty ? nil : .init(targets: targets),
                             text: announcementText.isEmpty ? nil : announcementText)
        }
        return Body(announce: announce, excerpt: excerpt.isEmpty ? nil : excerpt, heroMediaId: heroMediaID,
                    publishAt: publishAt, slug: slug, tags: tags)
    }

    /// The request as JSON (for logging and tests).
    public var json: JSONValue {
        var body: [String: JSONValue] = ["slug": .string(slug), "tags": .array(tags.map(JSONValue.string))]
        body["excerpt"] = excerpt.isEmpty ? .null : .string(excerpt)
        if let publishAt { body["publish_at"] = .string(ISO8601.string(publishAt)) }
        if let heroMediaID { body["hero_media_id"] = .string(heroMediaID) }
        // `announce` is omitted entirely unless the announcement is ticked (7.12).
        if postAnnouncement {
            var announce: [String: JSONValue] = [:]
            if !announcementText.isEmpty { announce["text"] = .string(announcementText) }
            if !syndicationAccountIDs.isEmpty {
                announce["syndication"] = ["targets": .array(syndicationAccountIDs.map { ["account_id": .string($0)] })]
            }
            body["announce"] = .object(announce)
        }
        return .object(body)
    }
}

/// Result of an export request: the text itself, or a queued job to follow.
public enum DocumentExport: Sendable, Equatable {
    case text(String)
    case job(exportID: String)
}

/// Documents, folders, templates, comments, versions, export and publishing (SPECIFICATION.md 7).
public struct DocumentService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    /// The 2 MB `PUT /content` limit (7.3).
    public static let maxBytes = 2_097_152

    // MARK: Browser

    public func list(scope: DocumentScope = .mine, folderID: String? = nil, query: String? = nil,
                     cursor: String? = nil, limit: Int = 100) async throws -> Page<DocumentItem> {
        try await api {
            let q = query?.trimmingCharacters(in: .whitespaces)
            let page = try await client.getDocuments(query: .init(
                limit: limit, cursor: cursor, scope: .init(rawValue: scope.rawValue), folderId: folderID,
                q: q?.isEmpty == false ? q : nil
            )).ok.body.json
            return Page(items: try page.data.map(DocumentItem.init), nextCursor: page.page.nextCursor, hasMore: page.page.hasMore)
        }
    }

    public func tree() async throws -> DocumentTree {
        try await api {
            let tree = try json(try await client.getDocumentsTree().ok.body.json)
            let folders = try (tree["folders"]?.arrayValue ?? []).map { try Remap.decode(DocFolderItem.self, from: $0) }
            let documents = try (tree["documents"]?.arrayValue ?? []).map { try Remap.decode(DocumentTree.Entry.self, from: $0) }
            return DocumentTree(folders: folders, documents: documents)
        }
    }

    public func document(_ id: String) async throws -> DocumentItem {
        try await api { try DocumentItem(try await client.getDocumentsId(path: .init(id: id)).ok.body.json) }
    }

    // MARK: Creating

    public func create(title: String, folderID: String? = nil, visibility: DocumentVisibility = .private,
                       orgID: String? = nil, markdown: String? = nil) async throws -> DocumentItem {
        try await api {
            let created = try await client.postDocuments(body: .json(.init(
                folderId: folderID, markdown: markdown, orgId: visibility == .org ? orgID : nil,
                title: title, visibility: .init(rawValue: visibility.rawValue)
            ))).created.body.json
            return try DocumentItem(created)
        }
    }

    public func create(fromTemplate templateID: String, title: String?, folderID: String? = nil,
                       visibility: DocumentVisibility = .private, orgID: String? = nil) async throws -> DocumentItem {
        try await api {
            let created = try await client.postDocumentsFromTemplate(body: .json(.init(
                folderId: folderID, orgId: visibility == .org ? orgID : nil, templateId: templateID,
                title: title?.isEmpty == false ? title : nil, visibility: .init(rawValue: visibility.rawValue)
            ))).created.body.json
            return try DocumentItem(created)
        }
    }

    public func templates() async throws -> [DocumentItem] {
        try await api { try await client.getDocumentsTemplates().ok.body.json.data.map(DocumentItem.init) }
    }

    /// Seeds Recipe, Meeting Notes, Release Notes, … (idempotent). Returns the titles created.
    public func seedDefaultTemplates() async throws -> [String] {
        try await api {
            switch try await client.postDocumentsTemplatesSeedDefaults() {
            case .ok(let ok): return try ok.body.json.created
            case .created(let created): return try created.body.json.created
            case let other: _ = try other.ok; return []
            }
        }
    }

    // MARK: Changing

    /// Rename, change the slug, visibility or organization (manager+).
    public func update(_ id: String, title: String? = nil, slug: String? = nil,
                       visibility: DocumentVisibility? = nil, orgID: String? = nil) async throws -> DocumentItem {
        try await api {
            try DocumentItem(try await client.patchDocumentsId(path: .init(id: id), body: .json(.init(
                orgId: orgID, slug: slug, title: title, visibility: visibility.flatMap { .init(rawValue: $0.rawValue) }
            ))).ok.body.json)
        }
    }

    /// Moves a document to a folder, or to the top level with `nil`.
    public func move(_ id: String, toFolder folderID: String?) async throws -> DocumentItem {
        try await api {
            try await withBodyPatch(["folder_id": .optional(folderID)]) {
                try DocumentItem(try await client.patchDocumentsId(path: .init(id: id), body: .json(.init())).ok.body.json)
            }
        }
    }

    /// Replaces the content. `ifMatch` is the document's version ETag; a stale one throws `version_conflict`.
    public func saveContent(_ id: String, markdown: String, ifMatch: String) async throws -> DocumentItem {
        try await api {
            try DocumentItem(try await client.putDocumentsIdContent(
                path: .init(id: id), headers: .init(ifMatch: ifMatch), body: .json(.init(markdown: markdown))
            ).ok.body.json)
        }
    }

    /// Soft delete (owner) → Trash.
    public func delete(_ id: String) async throws {
        try await api { _ = try await client.deleteDocumentsId(path: .init(id: id)).noContent }
    }

    /// Restores from Trash (counts as creating for Free limits).
    public func restore(_ id: String) async throws -> DocumentItem {
        try await api { try DocumentItem(try await client.postDocumentsIdRestore(path: .init(id: id)).ok.body.json) }
    }

    // MARK: Folders

    public func folders() async throws -> [DocFolderItem] {
        try await api { try await client.getDocFolders().ok.body.json.data.map(DocFolderItem.init) }
    }

    public static func validFolderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.count <= 80
    }

    public func createFolder(name: String, parentID: String? = nil) async throws -> DocFolderItem {
        guard Self.validFolderName(name) else {
            throw ILError(kind: .api(status: 422, code: "validation_failed"), message: "Folder names are 1–80 characters.")
        }
        return try await api {
            try DocFolderItem(try await client.postDocFolders(body: .json(.init(
                name: name.trimmingCharacters(in: .whitespaces), parentId: parentID
            ))).created.body.json)
        }
    }

    public func renameFolder(_ id: String, to name: String) async throws -> DocFolderItem {
        guard Self.validFolderName(name) else {
            throw ILError(kind: .api(status: 422, code: "validation_failed"), message: "Folder names are 1–80 characters.")
        }
        return try await api {
            try DocFolderItem(try await client.patchDocFoldersId(path: .init(id: id), body: .json(.init(name: name))).ok.body.json)
        }
    }

    /// Moves a folder under another, or to the top level with `nil`.
    public func moveFolder(_ id: String, toParent parentID: String?) async throws -> DocFolderItem {
        try await api {
            try await withBodyPatch(["parent_id": .optional(parentID)]) {
                try DocFolderItem(try await client.patchDocFoldersId(path: .init(id: id), body: .json(.init())).ok.body.json)
            }
        }
    }

    /// Deletes a folder; its documents move to the parent.
    public func deleteFolder(_ id: String) async throws {
        try await api { _ = try await client.deleteDocFoldersId(path: .init(id: id)).noContent }
    }

    /// Starts a folder export (`md` zip, `html` or `pdf`) and returns the export ID to follow.
    public func exportFolder(_ id: String, format: String = "md") async throws -> String {
        try await api {
            try await client.postDocFoldersIdExport(path: .init(id: id), body: .json(.init(format: .init(rawValue: format))))
                .accepted.body.json.exportId
        }
    }

    // MARK: Comments

    public func comments(_ id: String, includeResolved: Bool = false) async throws -> [DocCommentItem] {
        try await api {
            try await client.getDocumentsIdComments(path: .init(id: id), query: .init(includeResolved: includeResolved ? "true" : nil))
                .ok.body.json.data.map(DocCommentItem.init)
        }
    }

    /// Adds a comment. A top-level comment quotes the selected passage (`anchor: {quote}`, ≤ 500 characters).
    public func addComment(_ id: String, body: String, quote: String? = nil, parentID: String? = nil) async throws -> DocCommentItem {
        let trimmedQuote = quote.map { String($0.prefix(500)) }
        let extra: [String: JSONValue] = trimmedQuote.flatMap { $0.isEmpty ? nil : ["anchor": ["quote": .string($0)]] } ?? [:]
        return try await api {
            try await withBodyPatch(extra) {
                try DocCommentItem(try await client.postDocumentsIdComments(
                    path: .init(id: id), body: .json(.init(body: body, parentId: parentID))
                ).created.body.json)
            }
        }
    }

    public func editComment(_ id: String, commentID: String, body: String) async throws -> DocCommentItem {
        try await api {
            try DocCommentItem(try await client.patchDocumentsIdCommentsCid(
                path: .init(id: id, cid: commentID), body: .json(.init(body: body))
            ).ok.body.json)
        }
    }

    public func deleteComment(_ id: String, commentID: String) async throws {
        try await api { _ = try await client.deleteDocumentsIdCommentsCid(path: .init(id: id, cid: commentID)).noContent }
    }

    /// Resolves or reopens a thread. Returns when it was resolved (`nil` when reopened).
    @discardableResult
    public func resolveComment(_ id: String, commentID: String, resolved: Bool) async throws -> Date? {
        try await api {
            let result = try await client.postDocumentsIdCommentsCidResolve(
                path: .init(id: id, cid: commentID), body: .json(.init(resolved: resolved))
            ).ok.body.json
            return ISO8601.date(result.resolvedAt)
        }
    }

    // MARK: Versions

    public func versions(_ id: String) async throws -> [DocVersionItem] {
        try await api { try await client.getDocumentsIdVersions(path: .init(id: id)).ok.body.json.data.map(DocVersionItem.init) }
    }

    public func saveVersion(_ id: String, label: String) async throws -> DocVersionItem {
        try await api {
            try DocVersionItem(try await client.postDocumentsIdVersions(
                path: .init(id: id), body: .json(.init(label: label.isEmpty ? nil : label))
            ).created.body.json)
        }
    }

    public func version(_ id: String, versionID: String) async throws -> DocVersionItem {
        try await api { try DocVersionItem(try await client.getDocumentsIdVersionsVid(path: .init(id: id, vid: versionID)).ok.body.json) }
    }

    /// Restores a version as a new change. Returns whether anything changed.
    @discardableResult
    public func restoreVersion(_ id: String, versionID: String) async throws -> Bool {
        try await api { try await client.postDocumentsIdVersionsVidRestore(path: .init(id: id, vid: versionID)).ok.body.json.changed }
    }

    // MARK: Export

    /// `md` and `html` return the text; `pdf` queues a job (`202 {export_id}`).
    public func export(_ id: String, format: String) async throws -> DocumentExport {
        try await api {
            switch try await client.getDocumentsIdExport(path: .init(id: id), query: .init(format: .init(rawValue: format))) {
            case .ok(let ok):
                return .text(try await String(collecting: ok.body.textMarkdown, upTo: 8 * 1_048_576))
            case .accepted(let accepted):
                return .job(exportID: try accepted.body.json.exportId)
            case let other:
                _ = try other.ok
                return .text("")
            }
        }
    }

    // MARK: Blog

    /// Publishes, schedules or updates the blog post (owner, verified email).
    public func publish(_ id: String, _ request: PublishRequest) async throws -> DocumentItem {
        if let message = request.validationMessage {
            throw ILError(kind: .api(status: 422, code: "validation_failed"), message: message)
        }
        return try await api {
            try DocumentItem(try await client.postDocumentsIdPublish(path: .init(id: id), body: .json(request.body)).ok.body.json)
        }
    }

    public func unpublish(_ id: String) async throws {
        try await api { _ = try await client.deleteDocumentsIdPublish(path: .init(id: id)).noContent }
    }
}

public extension Session {
    var documents: DocumentService { DocumentService(client: client) }
}
