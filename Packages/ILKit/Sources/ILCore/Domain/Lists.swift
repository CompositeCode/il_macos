import Foundation
import ILAPI

/// A list (SPECIFICATION.md 8).
public struct ListItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var description: String?
    public var folderID: String?
    public var parentListID: String?
    public var visibility: String
    public var rowCount: Int
    public var schemaVersion: Int
    public var source: String
    public var route: String
    public var ownerID: String
    public var myRole: String?
    public var fields: [FieldItem]
    /// `?expand=views`.
    public var views: [ViewItem]
    /// `?expand=watching`; nil when not expanded.
    public var watching: Bool?
    /// `?expand=breadcrumbs`: visible ancestors, root first.
    public var breadcrumbs: [Crumb]
    public var ownerHandle: String?
    /// GitHub-backed lists: `owner/repo`.
    public var githubRepo: String?
    public var deletedAt: Date?
    public var updatedAt: Date?

    public struct Crumb: Hashable, Sendable, Identifiable { public var id: String; public var title: String }

    public init(_ v: JSONValue) {
        id = v["id"]?.stringValue ?? ""
        title = v["title"]?.stringValue ?? ""
        description = v["description"]?.stringValue
        folderID = v["folder_id"]?.stringValue
        parentListID = v["parent_list_id"]?.stringValue
        visibility = v["visibility"]?.stringValue ?? "private"
        rowCount = v["row_count"]?.intValue ?? 0
        schemaVersion = v["schema_version"]?.intValue ?? 1
        source = v["source"]?.stringValue ?? "local"
        route = v["route"]?.stringValue ?? ""
        ownerID = v["owner_id"]?.stringValue ?? ""
        myRole = v["my_role"]?.stringValue
        fields = (v["fields"]?.arrayValue ?? []).map(FieldItem.init).sorted { $0.displayOrder < $1.displayOrder }
        views = (v["views"]?.arrayValue ?? []).map(ViewItem.init)
        watching = v["watching"]?.boolValue
        breadcrumbs = (v["breadcrumbs"]?.arrayValue ?? []).map { Crumb(id: $0["id"]?.stringValue ?? "", title: $0["title"]?.stringValue ?? "") }
        ownerHandle = v["owner"]?["handle"]?.stringValue
        githubRepo = v["github"]?["repo"]?.stringValue
        deletedAt = ISO8601.date(v["deleted_at"]?.stringValue)
        updatedAt = ISO8601.date(v["updated_at"]?.stringValue)
    }

    public var isGitHub: Bool { source == "github" }
    public var isOwner: Bool { (myRole ?? "owner") == "owner" }
    public var canComment: Bool { ["commenter", "editor", "manager", "owner"].contains(myRole ?? "owner") }

    public var schemaETag: String { "W/\"\(schemaVersion)\"" }
    public var canEditRows: Bool { ["editor", "manager", "owner"].contains(myRole ?? "owner") }
    public var canManage: Bool { ["manager", "owner"].contains(myRole ?? "owner") }
}

/// A field in a list's schema (8.4).
public struct FieldItem: Identifiable, Hashable, Sendable {
    public struct Option: Hashable, Sendable {
        public var value: String; public var label: String; public var color: String?
        public init(value: String, label: String, color: String? = nil) { self.value = value; self.label = label; self.color = color }
    }
    public var key: String
    public var label: String
    public var type: String
    public var required: Bool
    public var hidden: Bool
    public var displayOrder: Int
    public var options: [Option]
    public var helpText: String?
    public var placeholder: String?
    public var archivedAt: String?
    /// `validation` (min/max, integer, lengths, pattern, multiple, max_selections, list_id, currency).
    public var validation: JSONValue?
    /// "Show this field when…": a RuleGroup, or nil to always show.
    public var visibility: JSONValue?
    public var defaultValue: JSONValue?
    /// `now`, `today` or `current_user`.
    public var defaultDynamic: String?
    public var raw: JSONValue
    public var id: String { key }
    public var isArchived: Bool { archivedAt != nil }

    public init(_ v: JSONValue) {
        raw = v
        key = v["key"]?.stringValue ?? ""
        label = v["label"]?.stringValue ?? ""
        type = v["type"]?.stringValue ?? "text"
        required = v["required"]?.boolValue ?? false
        hidden = v["hidden"]?.boolValue ?? false
        displayOrder = v["display_order"]?.intValue ?? 0
        options = (v["options"]?.arrayValue ?? []).map {
            Option(value: $0["value"]?.stringValue ?? "", label: $0["label"]?.stringValue ?? $0["value"]?.stringValue ?? "", color: $0["color"]?.stringValue)
        }
        helpText = v["help_text"]?.stringValue
        placeholder = v["placeholder"]?.stringValue
        archivedAt = v["archived_at"]?.stringValue
        validation = JSONValue.present(v["validation"])
        visibility = JSONValue.present(v["visibility"])
        defaultValue = JSONValue.present(v["default_value"])
        defaultDynamic = v["default_dynamic"]?.stringValue
    }

    /// Display names for the type picker (8.4).
    public static let typeNames: [String: String] = [
        "text": "Text", "textarea": "Long text", "markdown": "Markdown", "number": "Number", "currency": "Currency",
        "boolean": "Checkbox", "date": "Date", "datetime": "Date & time", "email": "Email", "url": "URL", "tel": "Phone",
        "select": "Single select", "multiselect": "Multi select", "priority": "Priority", "rating": "Rating",
        "duration": "Duration", "location": "Location", "user": "Person", "list_ref": "Link to row", "image": "Image", "file": "File",
    ]

    public var typeName: String { Self.typeNames[type] ?? type }
    public var hasOptions: Bool { ["select", "multiselect", "priority"].contains(type) }
    public var isMultiple: Bool { type == "multiselect" || validation?["multiple"]?.boolValue == true }

    /// The API's key pattern (`^[a-z][a-z0-9_]{0,62}$`).
    public static func isValidKey(_ key: String) -> Bool {
        key.range(of: "^[a-z][a-z0-9_]{0,62}$", options: .regularExpression) != nil
    }

    public static let types = ["text", "textarea", "markdown", "number", "currency", "boolean", "date", "datetime", "email", "url", "tel",
                               "select", "multiselect", "priority", "rating", "duration", "location", "user", "list_ref", "image", "file"]

    /// A key derived from a label: lowercase letters, numbers and underscores, starting with a letter.
    public static func key(for label: String) -> String {
        var key = label.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.reduce("") { $0 + String($1) }
        while key.contains("__") { key = key.replacingOccurrences(of: "__", with: "_") }
        key = key.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if key.first?.isLetter != true { key = "f_" + key }
        return String(key.prefix(63))
    }
}

/// A row: values by field key, with its version for If-Match (8.5).
public struct RowItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var data: [String: JSONValue]
    public var version: Int
    public var position: String
    public var updatedAt: Date?

    public init(id: String, data: [String: JSONValue], version: Int, position: String, updatedAt: Date? = nil) {
        self.id = id
        self.data = data
        self.version = version
        self.position = position
        self.updatedAt = updatedAt
    }

    public init(_ v: JSONValue) {
        id = v["id"]?.stringValue ?? ""
        data = v["data"]?.objectValue ?? [:]
        version = v["version"]?.intValue ?? 1
        position = v["position"]?.stringValue ?? ""
        updatedAt = ISO8601.date(v["updated_at"]?.stringValue)
    }

    public var etag: String { "W/\"\(version)\"" }

    public func text(_ key: String) -> String {
        switch data[key] {
        case .string(let s): s
        case .number(let n): n == n.rounded() ? String(Int(n)) : String(n)
        case .bool(let b): b ? "Yes" : "No"
        case .array(let a): a.compactMap(\.stringValue).joined(separator: ", ")
        case .object(let o): o["label"]?.stringValue ?? JSONValue.object(o).jsonString()
        default: ""
        }
    }
}

/// One field changed on both sides (`409 version_conflict`).
public struct RowConflictItem: Hashable, Sendable {
    public var key: String
    public var base: JSONValue?
    public var mine: JSONValue?
    public var theirs: JSONValue?

    public init(key: String, base: JSONValue?, mine: JSONValue?, theirs: JSONValue?) {
        self.key = key
        self.base = base
        self.mine = mine
        self.theirs = theirs
    }
}

/// One page of rows with the (capped) total (`include=total`).
public struct RowsPage: Sendable {
    public var rows: [RowItem]
    public var total: Int?
    public var hasMore: Bool
    public var nextCursor: String?

    public init(rows: [RowItem], total: Int?, hasMore: Bool, nextCursor: String?) {
        self.rows = rows
        self.total = total
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }
}

public struct ListContributorItem: Identifiable, Hashable, Sendable {
    public var id: String, handle: String, displayName: String, edits: Int, added: Int, lastContributedAt: Date?
}

public struct GitHubRepoItem: Identifiable, Hashable, Sendable {
    public var owner: String, name: String, fullName: String, isPrivate: Bool, hasIssues: Bool
    public var id: String { fullName }
}

public enum RowSaveResult: Sendable {
    case saved(RowItem)
    case conflict([RowConflictItem], current: RowItem?)
}

/// A saved view (8.6).
public struct ViewItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public var scope: String
    public var isDefault: Bool
    public var config: JSONValue

    public init(_ v: JSONValue) {
        id = v["id"]?.stringValue ?? ""
        name = v["name"]?.stringValue ?? ""
        kind = v["kind"]?.stringValue ?? "table"
        scope = v["scope"]?.stringValue ?? "personal"
        isDefault = v["is_default"]?.boolValue ?? false
        config = v["config"] ?? [:]
    }

    /// The first sort key (`config.sort[0]`), as `<field>:asc|desc`; the API sorts by one key.
    public var sort: String? {
        if let first = config["sort"]?.arrayValue?.first, let field = first["field"]?.stringValue {
            return "\(field):\(first["direction"]?.stringValue ?? "asc")"
        }
        return config["sort"]?.stringValue
    }
    public var filter: JSONValue? { JSONValue.present(config["filter"]) }
    public var groupBy: String? { config["group_by"]?.stringValue }
    /// Kanban columns: `kanban_field`, falling back to `group_by`.
    public var kanbanField: String? { config["kanban_field"]?.stringValue ?? groupBy }
    public var dateField: String? { config["date_field"]?.stringValue }
    public var coverField: String? { config["cover_field"]?.stringValue }
    public var parentField: String? { config["parent_field"]?.stringValue }
    public var hiddenFields: [String] {
        (config["hidden_columns"]?.arrayValue ?? config["hidden_fields"]?.arrayValue)?.compactMap(\.stringValue) ?? []
    }
    public var columnOrder: [String] { config["column_order"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    public var isShared: Bool { scope == "shared" }

    /// A config with one key changed (nil removes it), keeping every other key as read.
    public func config(setting key: String, to value: JSONValue?) -> JSONValue {
        var object = config.objectValue ?? [:]
        object[key] = value
        return .object(object)
    }

    public static let kinds = ["table", "kanban", "calendar", "gallery", "tree"]
    public static func kindName(_ kind: String) -> String {
        ["table": "Table", "kanban": "Kanban", "calendar": "Calendar", "gallery": "Gallery", "tree": "Tree"][kind] ?? kind.capitalized
    }
}

/// A list template (`GET /v1/list-templates`): global or mine, with fields and example rows.
public struct ListTemplateItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var description: String?
    public var scope: String
    public var fields: [FieldItem]
    public var sampleRows: [[String: JSONValue]]
    /// "AI / Powered" badge.
    public var powered: Bool
    public var raw: JSONValue

    public init(_ v: JSONValue) {
        raw = v
        id = v["id"]?.stringValue ?? ""
        name = v["name"]?.stringValue ?? ""
        description = v["description"]?.stringValue
        scope = v["scope"]?.stringValue ?? (v["builtin"]?.boolValue == true ? "builtin" : "personal")
        fields = (v["fields"]?.arrayValue ?? []).map(FieldItem.init)
        sampleRows = (v["sample_rows"]?.arrayValue ?? []).compactMap { $0["data"]?.objectValue ?? $0.objectValue }
        powered = v["powered"]?.boolValue ?? false
    }
}

public struct ListFolderItem: Identifiable, Hashable, Sendable {
    public var id: String, name: String, parentID: String?
    public var listCount: Int = 0

    public init(id: String, name: String, parentID: String?, listCount: Int = 0) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.listCount = listCount
    }
}

public struct RowCommentItem: Identifiable, Hashable, Sendable {
    public var id: String, body: String, authorHandle: String, authorName: String, authorID: String, createdAt: Date?, parentID: String?
}

/// Lists, fields, rows, views, folders, templates and connections (SPECIFICATION.md 8).
public struct ListService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    // MARK: Lists

    public func lists(scope: String = "mine", folderID: String? = nil, query: String? = nil) async throws -> [ListItem] {
        try await api {
            let value = try json(try await client.getLists(query: .init(scope: .init(rawValue: scope), folderId: folderID, q: query)).ok.body.json)
            return (value["data"]?.arrayValue ?? []).map(ListItem.init)
        }
    }

    public func list(_ id: String) async throws -> ListItem {
        try await api {
            let (output, raw) = try await withRawResponse {
                try await client.getListsId(path: .init(id: id), query: .init(expand: "fields,views,owner,my_role,watching,breadcrumbs"))
            }
            return ListItem(try Self.complete(json(output.ok.body.json), raw: raw))
        }
    }

    /// Creates a list from fields (or a template), with optional initial rows.
    public func create(title: String, description: String?, visibility: String, folderID: String?, parentListID: String?,
                       fields: [JSONValue], templateID: String? = nil, rows: [JSONValue] = []) async throws -> ListItem {
        try await api {
            // Every field needs a display order; fill it from the position when the caller left it out.
            let ordered: [JSONValue] = fields.enumerated().map { offset, field in
                guard case .object(var object) = field else { return field }
                if object["display_order"] == nil { object["display_order"] = .number(Double(offset)) }
                return .object(object)
            }
            var body: [String: JSONValue] = ["title": .string(title), "visibility": .string(visibility), "fields": .array(ordered.map(Self.expressible))]
            if let description, !description.isEmpty { body["description"] = .string(description) }
            if let folderID { body["folder_id"] = .string(folderID) }
            if let parentListID { body["parent_list_id"] = .string(parentListID) }
            if let templateID { body["template_id"] = .string(templateID) }
            // Initial rows are plain `{key: value}` objects, validated all or nothing.
            if !rows.isEmpty { body["initial_rows"] = .array(rows.map { $0["data"] ?? $0 }) }
            // The generated body drops `visibility` rules (an anyOf with null); send the fields as given (A-26).
            return try await withBodyPatch(["fields": .array(ordered)]) {
                try ListItem(json(try await client.postLists(body: .json(try payload(.object(body)))).created.body.json))
            }
        }
    }

    public func update(_ id: String, _ changes: [String: JSONValue]) async throws -> ListItem {
        try await api { try ListItem(json(try await client.patchListsId(path: .init(id: id), body: .json(try payload(.object(changes)))).ok.body.json)) }
    }

    public func delete(_ id: String) async throws { try await api { _ = try await client.deleteListsId(path: .init(id: id)).noContent } }
    public func restore(_ id: String) async throws -> ListItem {
        try await api { try ListItem(json(try await client.postListsIdRestore(path: .init(id: id)).ok.body.json)) }
    }

    public func duplicate(_ id: String, title: String, includeRows: Bool) async throws -> ListItem {
        try await api {
            try ListItem(json(try await client.postListsIdDuplicate(path: .init(id: id),
                body: .json(try payload(["title": .string(title), "include_rows": .bool(includeRows)]))).created.body.json))
        }
    }

    public func transfer(_ id: String, toHandle: String) async throws -> ListItem {
        try await api { try ListItem(json(try await client.postListsIdTransfer(path: .init(id: id), body: .json(try payload(["handle": .string(toHandle)]))).ok.body.json)) }
    }

    public func saveAsTemplate(_ id: String, name: String, includeRows: Bool) async throws {
        try await api { _ = try await client.postListsIdSaveAsTemplate(path: .init(id: id), body: .json(try payload(["name": .string(name), "include_rows": .bool(includeRows)]))).created }
    }

    public func templates() async throws -> [ListTemplateItem] {
        try await api {
            let (output, raw) = try await withRawResponse { try await client.getListTemplates() }
            let value = try Self.complete(json(output.ok.body.json), raw: raw)
            return (value["data"]?.arrayValue ?? []).map(ListTemplateItem.init)
        }
    }

    // MARK: Fields (manager+, If-Match schema version)

    public func fields(_ id: String, includeArchived: Bool = false) async throws -> [FieldItem] {
        try await api {
            let (output, raw) = try await withRawResponse {
                try await client.getListsIdFields(path: .init(id: id), query: .init(includeArchived: includeArchived ? "true" : nil))
            }
            let value = try Self.complete(json(output.ok.body.json), raw: raw)
            return (value["data"]?.arrayValue ?? value["fields"]?.arrayValue ?? []).map(FieldItem.init)
        }
    }

    public func addField(_ id: String, _ field: JSONValue, schemaETag: String) async throws -> FieldItem {
        try await api {
            try await withBodyPatch(Self.unexpressedFieldKeys(field)) {
                let (output, raw) = try await withRawResponse {
                    try await client.postListsIdFields(path: .init(id: id), headers: .init(ifMatch: schemaETag), body: .json(try payload(Self.expressible(field))))
                }
                return FieldItem(try Self.complete(json(output.created.body.json), raw: raw))
            }
        }
    }

    /// Field keys the generated bodies can't carry (`visibility` is an anyOf with null): sent as a body patch.
    static func unexpressedFieldKeys(_ field: JSONValue) -> [String: JSONValue] {
        guard let visibility = field["visibility"] else { return [:] }
        return ["visibility": visibility]
    }

    /// The raw response when it was captured: the generated `Field` drops `visibility` and `ViewConfig`
    /// drops `filter` (anyOf with null), so list services read those from the raw JSON.
    static func complete(_ typed: JSONValue, raw: JSONValue?) -> JSONValue {
        raw ?? typed
    }

    /// The field without the keys the generated body can't decode (they go in the body patch).
    static func expressible(_ field: JSONValue) -> JSONValue {
        guard case .object(var object) = field else { return field }
        object["visibility"] = nil
        return .object(object)
    }

    /// A view body without `config.filter` (sent in the body patch with the whole config).
    static func expressibleView(_ body: [String: JSONValue]) -> [String: JSONValue] {
        var body = body
        if case .object(var config)? = body["config"] {
            config["filter"] = nil
            body["config"] = .object(config)
        }
        return body
    }

    /// Changes a field. With `dryRun`, returns how many rows wouldn't fit a new type ("Check rows").
    public func updateField(_ id: String, key: String, _ changes: JSONValue, schemaETag: String, dryRun: Bool = false) async throws -> (failing: Int, rows: [String]) {
        try await api {
            let output = try await withBodyPatch(Self.unexpressedFieldKeys(changes)) {
                try await client.patchListsIdFieldsKey(path: .init(id: id, key: key), query: .init(dryRun: dryRun ? "true" : nil),
                                                       headers: .init(ifMatch: schemaETag), body: .json(try payload(Self.expressible(changes))))
            }
            let value = try json(try output.ok.body.json)
            return (value["failing_count"]?.intValue ?? 0, value["failing_rows"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
    }

    public func archiveField(_ id: String, key: String, schemaETag: String) async throws {
        try await api { _ = try await client.deleteListsIdFieldsKey(path: .init(id: id, key: key), headers: .init(ifMatch: schemaETag)).noContent }
    }

    public func restoreField(_ id: String, key: String, schemaETag: String) async throws {
        try await api { _ = try await client.postListsIdFieldsKeyRestore(path: .init(id: id, key: key), headers: .init(ifMatch: schemaETag)).ok }
    }

    public func reorderFields(_ id: String, keys: [String], schemaETag: String) async throws {
        try await api {
            _ = try await client.putListsIdFieldsOrder(path: .init(id: id), headers: .init(ifMatch: schemaETag),
                                                     body: .json(try payload(["keys": .array(keys.map(JSONValue.string))]))).ok
        }
    }

    // MARK: Rows

    /// Rows with server-side filter (RuleGroup JSON) and a single sort key `<field>:asc|desc`.
    public func rows(_ id: String, viewID: String? = nil, filter: JSONValue? = nil, sort: String? = nil,
                     cursor: String? = nil, limit: Int = 100) async throws -> Page<RowItem> {
        try await api {
            let value = try json(try await client.getListsIdRows(path: .init(id: id), query: .init(
                limit: limit, cursor: cursor, viewId: viewID, filter: filter.map { $0.jsonString() }, sort: sort)).ok.body.json)
            return Page(items: (value["data"]?.arrayValue ?? []).map(RowItem.init),
                        nextCursor: value["page"]?["next_cursor"]?.stringValue, hasMore: value["page"]?["has_more"]?.boolValue ?? false)
        }
    }

    /// One page for the grid: offset paging (random access, `offset` ≤ 10,000) or a cursor, with the
    /// filtered total (`include=total`, capped at 10,000 by the server: A-27).
    public func rowsPage(_ id: String, viewID: String? = nil, filter: JSONValue? = nil, sort: String? = nil, search: String? = nil,
                         offset: Int? = nil, cursor: String? = nil, limit: Int = 100, includeTotal: Bool = true) async throws -> RowsPage {
        try await api {
            let value = try json(try await client.getListsIdRows(path: .init(id: id), query: .init(
                limit: min(max(limit, 1), 100), cursor: cursor, include: includeTotal ? "total" : nil, viewId: viewID,
                filter: filter.map { $0.jsonString() }, sort: sort, q: search?.isEmpty == false ? search : nil,
                offset: cursor == nil ? offset : nil)).ok.body.json)
            return RowsPage(rows: (value["data"]?.arrayValue ?? []).map(RowItem.init), total: value["page"]?["total"]?.intValue,
                            hasMore: value["page"]?["has_more"]?.boolValue ?? false, nextCursor: value["page"]?["next_cursor"]?.stringValue)
        }
    }

    /// Every row matching a query, page by page, up to `limit` (board, calendar, gallery and tree views).
    public func allRows(_ id: String, viewID: String? = nil, filter: JSONValue? = nil, sort: String? = nil, search: String? = nil,
                        limit: Int = 2_000) async throws -> (rows: [RowItem], truncated: Bool) {
        var rows: [RowItem] = []
        var cursor: String?
        repeat {
            let page = try await rowsPage(id, viewID: viewID, filter: filter, sort: sort, search: search, cursor: cursor, includeTotal: false)
            rows += page.rows
            cursor = page.hasMore ? page.nextCursor : nil
        } while cursor != nil && rows.count < limit
        return (Array(rows.prefix(limit)), cursor != nil)
    }

    public func row(_ listID: String, rowID: String) async throws -> RowItem {
        try await api { RowItem(try json(try await client.getListsIdRowsRowId(path: .init(id: listID, rowId: rowID)).ok.body.json)) }
    }

    public func addRow(_ id: String, data: [String: JSONValue]) async throws -> RowItem {
        try await api { RowItem(try json(try await client.postListsIdRows(path: .init(id: id), body: .json(try payload(["data": .object(data)]))).created.body.json)) }
    }

    /// Adds up to 500 rows, all or nothing.
    public func addRows(_ id: String, rows: [[String: JSONValue]], idempotencyKey: String = UUID().uuidString) async throws -> Int {
        try await api {
            let body: JSONValue = ["rows": .array(rows.map { ["data": .object($0)] })]
            return try json(try await client.postListsIdRowsBatch(path: .init(id: id), headers: .init(idempotencyKey: idempotencyKey), body: .json(try payload(body))).created.body.json)["count"]?.intValue ?? 0
        }
    }

    /// Adds up to 500 rows, all or nothing, and returns them (`rows:batch` answers `{count, data}`).
    public func batchAddRows(_ id: String, rows: [[String: JSONValue]], idempotencyKey: String = UUID().uuidString) async throws -> [RowItem] {
        try await api {
            let body: JSONValue = ["rows": .array(rows.map { ["data": .object($0)] })]
            let value = try json(try await client.postListsIdRowsBatch(path: .init(id: id), headers: .init(idempotencyKey: idempotencyKey), body: .json(try payload(body))).created.body.json)
            return (value["data"]?.arrayValue ?? []).map(RowItem.init)
        }
    }

    /// Edits a row with If-Match; a conflicting edit returns the per-field conflicts instead of throwing.
    public func updateRow(_ listID: String, _ row: RowItem, changes: [String: JSONValue]) async throws -> RowSaveResult {
        let expect = changes.keys.reduce(into: [String: JSONValue]()) { $0[$1] = row.data[$1] ?? .null }
        return try await patchRow(listID, rowID: row.id, version: row.version, changes: changes, expect: expect)
    }

    /// `PATCH …/rows/{rowId}` with `{changes, expect}` and `If-Match: W/"<version>"`. A stale version still saves
    /// when every changed key is unchanged on the server or equals `expect`; otherwise `.conflict`.
    public func patchRow(_ listID: String, rowID: String, version: Int, changes: [String: JSONValue],
                         expect: [String: JSONValue]) async throws -> RowSaveResult {
        do {
            let body: JSONValue = ["changes": .object(changes), "expect": .object(expect)]
            let saved = try await client.patchListsIdRowsRowId(path: .init(id: listID, rowId: rowID), headers: .init(ifMatch: "W/\"\(version)\""),
                                                               body: .json(try payload(body))).ok.body.json
            return .saved(RowItem(try json(saved)))
        } catch {
            let failure = ILError.from(error)
            guard failure.isVersionConflict else { throw failure }
            let conflicts = (failure.details?["conflicts"]?.arrayValue ?? []).map {
                RowConflictItem(key: $0["key"]?.stringValue ?? "", base: $0["base"], mine: $0["mine"], theirs: $0["theirs"])
            }
            return .conflict(conflicts, current: failure.details?["current"].map(RowItem.init))
        }
    }

    public func deleteRow(_ listID: String, _ row: RowItem) async throws {
        try await api { _ = try await client.deleteListsIdRowsRowId(path: .init(id: listID, rowId: row.id), headers: .init(ifMatch: row.etag)).noContent }
    }

    /// Deletes up to 500 rows, all or nothing; returns the deleted IDs.
    @discardableResult
    public func deleteRows(_ listID: String, ids: [String]) async throws -> [String] {
        try await api {
            let value = try json(try await client.postListsIdRowsBatchDelete(path: .init(id: listID), body: .json(try payload(["row_ids": .array(ids.map(JSONValue.string))]))).ok.body.json)
            return value["row_ids"]?.arrayValue?.compactMap(\.stringValue) ?? ids
        }
    }

    public func restoreRow(_ listID: String, rowID: String) async throws -> RowItem {
        try await api { RowItem(try json(try await client.postListsIdRowsRowIdRestore(path: .init(id: listID, rowId: rowID)).ok.body.json)) }
    }

    /// Moves a row after or before another (fractional index). Used after creating, since `after_id` on create is ignored.
    public func moveRow(_ listID: String, _ row: RowItem, after: String? = nil, before: String? = nil) async throws -> RowItem {
        try await api {
            var body: [String: JSONValue] = [:]
            if let after { body["after_id"] = .string(after) }
            if let before { body["before_id"] = .string(before) }
            return RowItem(try json(try await client.putListsIdRowsRowIdPosition(path: .init(id: listID, rowId: row.id), headers: .init(ifMatch: row.etag),
                                                                                   body: .json(try payload(.object(body)))).ok.body.json))
        }
    }

    /// Moves a row by ID; `version` (when known) is sent as If-Match.
    public func moveRow(_ listID: String, rowID: String, version: Int?, after: String? = nil, before: String? = nil) async throws -> RowItem {
        try await api {
            var body: [String: JSONValue] = [:]
            if let after { body["after_id"] = .string(after) }
            if let before { body["before_id"] = .string(before) }
            return RowItem(try json(try await client.putListsIdRowsRowIdPosition(path: .init(id: listID, rowId: rowID), headers: .init(ifMatch: version.map { "W/\"\($0)\"" }),
                                                                                   body: .json(try payload(.object(body)))).ok.body.json))
        }
    }

    /// Up to 100 contributors, most edits first (status bar popover).
    public func contributors(_ listID: String) async throws -> [ListContributorItem] {
        try await api {
            (try json(try await client.getListsIdContributors(path: .init(id: listID)).ok.body.json)["data"]?.arrayValue ?? []).map {
                ListContributorItem(id: $0["id"]?.stringValue ?? "", handle: $0["handle"]?.stringValue ?? "",
                                    displayName: $0["display_name"]?.stringValue ?? $0["handle"]?.stringValue ?? "",
                                    edits: $0["edits"]?.intValue ?? 0, added: $0["added"]?.intValue ?? 0,
                                    lastContributedAt: ISO8601.date($0["last_contributed_at"]?.stringValue))
            }
        }
    }

    public func history(_ listID: String, rowID: String) async throws -> [JSONValue] {
        try await api { try json(try await client.getListsIdRowsRowIdHistory(path: .init(id: listID, rowId: rowID)).ok.body.json)["data"]?.arrayValue ?? [] }
    }

    public func restoreRowVersion(_ listID: String, rowID: String, version: Int) async throws -> RowItem {
        try await api { RowItem(try json(try await client.postListsIdRowsRowIdHistoryVersionRestore(path: .init(id: listID, rowId: rowID, version: String(version))).ok.body.json)) }
    }

    public func comments(_ listID: String, rowID: String) async throws -> [RowCommentItem] {
        try await api {
            (try json(try await client.getListsIdRowsRowIdComments(path: .init(id: listID, rowId: rowID)).ok.body.json)["data"]?.arrayValue ?? []).map(Self.comment)
        }
    }

    public func addComment(_ listID: String, rowID: String, body: String, parentID: String? = nil) async throws -> RowCommentItem {
        try await api {
            var payloadBody: [String: JSONValue] = ["body": .string(body)]
            if let parentID { payloadBody["parent_id"] = .string(parentID) }
            return Self.comment(try json(try await client.postListsIdRowsRowIdComments(path: .init(id: listID, rowId: rowID), body: .json(try payload(.object(payloadBody)))).created.body.json))
        }
    }

    public func deleteComment(_ listID: String, rowID: String, commentID: String) async throws {
        try await api { _ = try await client.deleteListsIdRowsRowIdCommentsCommentId(path: .init(id: listID, rowId: rowID, commentId: commentID)).noContent }
    }

    static func comment(_ v: JSONValue) -> RowCommentItem {
        RowCommentItem(id: v["id"]?.stringValue ?? "", body: v["body"]?.stringValue ?? "",
                       authorHandle: v["author"]?["handle"]?.stringValue ?? "", authorName: v["author"]?["display_name"]?.stringValue ?? "",
                       authorID: v["author"]?["id"]?.stringValue ?? "", createdAt: ISO8601.date(v["created_at"]?.stringValue),
                       parentID: v["parent_id"]?.stringValue)
    }

    // MARK: Views

    public func views(_ id: String) async throws -> [ViewItem] {
        try await api {
            let (output, raw) = try await withRawResponse { try await client.getListsIdViews(path: .init(id: id)) }
            return (try Self.complete(json(output.ok.body.json), raw: raw)["data"]?.arrayValue ?? []).map(ViewItem.init)
        }
    }

    public func createView(_ id: String, name: String, kind: String, shared: Bool, config: JSONValue = [:]) async throws -> ViewItem {
        try await api {
            let body: JSONValue = ["name": .string(name), "kind": .string(kind), "scope": .string(shared ? "shared" : "personal"), "config": config]
            // `config.filter` is an anyOf with null that the generated body drops: send the config as given.
            return try await withBodyPatch(["config": config]) {
                let (output, raw) = try await withRawResponse {
                    try await client.postListsIdViews(path: .init(id: id), body: .json(try payload(.object(Self.expressibleView(body.objectValue ?? [:])))))
                }
                return ViewItem(try Self.complete(json(output.created.body.json), raw: raw))
            }
        }
    }

    public func updateView(_ id: String, viewID: String, _ changes: [String: JSONValue]) async throws -> ViewItem {
        try await api {
            try await withBodyPatch(changes["config"].map { ["config": $0] } ?? [:]) {
                let (output, raw) = try await withRawResponse {
                    try await client.patchListsIdViewsViewId(path: .init(id: id, viewId: viewID), body: .json(try payload(.object(Self.expressibleView(changes)))))
                }
                return ViewItem(try Self.complete(json(output.ok.body.json), raw: raw))
            }
        }
    }

    public func deleteView(_ id: String, viewID: String) async throws {
        try await api { _ = try await client.deleteListsIdViewsViewId(path: .init(id: id, viewId: viewID)).noContent }
    }

    public func forkView(_ id: String, viewID: String) async throws -> ViewItem {
        try await api { ViewItem(try json(try await client.postListsIdViewsViewIdFork(path: .init(id: id, viewId: viewID)).created.body.json)) }
    }

    /// Makes a shared view the list's default for everyone (manager+).
    @discardableResult
    public func setDefaultViewForEveryone(_ id: String, viewID: String) async throws -> ViewItem {
        try await updateView(id, viewID: viewID, ["is_default": true])
    }

    public func setDefaultView(_ id: String, viewID: String) async throws {
        try await api { _ = try await client.putListsIdViewsPrefs(path: .init(id: id), body: .json(try payload(["default_view_id": .string(viewID)]))).noContent }
    }

    // MARK: Folders, connections, import/export, GitHub

    public func folders() async throws -> [ListFolderItem] {
        try await api {
            (try json(try await client.getListFolders().ok.body.json)["data"]?.arrayValue ?? []).map {
                ListFolderItem(id: $0["id"]?.stringValue ?? "", name: $0["name"]?.stringValue ?? "", parentID: $0["parent_id"]?.stringValue,
                               listCount: $0["list_count"]?.intValue ?? 0)
            }
        }
    }

    public func createFolder(name: String, parentID: String?) async throws {
        try await api {
            var body: [String: JSONValue] = ["name": .string(name)]
            if let parentID { body["parent_id"] = .string(parentID) }
            _ = try await client.postListFolders(body: .json(try payload(.object(body)))).created
        }
    }

    public func renameFolder(_ id: String, name: String) async throws {
        try await api { _ = try await client.patchListFoldersId(path: .init(id: id), body: .json(try payload(["name": .string(name)]))).ok }
    }

    /// Moves a folder under another (nil = top level; an explicit null, A-26).
    public func moveFolder(_ id: String, toParent parentID: String?) async throws {
        try await api {
            try await withBodyPatch(["parent_id": .optional(parentID)]) {
                _ = try await client.patchListFoldersId(path: .init(id: id), body: .json(try payload([:]))).ok
            }
        }
    }

    /// Moves a list into a folder (nil = no folder).
    @discardableResult
    public func move(_ id: String, toFolder folderID: String?) async throws -> ListItem {
        try await api {
            try await withBodyPatch(["folder_id": .optional(folderID)]) {
                try ListItem(json(try await client.patchListsId(path: .init(id: id), body: .json(try payload([:]))).ok.body.json))
            }
        }
    }

    /// Sets or clears the parent list (nil = top level).
    @discardableResult
    public func setParent(_ id: String, parentListID: String?) async throws -> ListItem {
        try await api {
            try await withBodyPatch(["parent_list_id": .optional(parentListID)]) {
                try ListItem(json(try await client.patchListsId(path: .init(id: id), body: .json(try payload([:]))).ok.body.json))
            }
        }
    }

    /// Deletes a folder; its lists and subfolders move up to the parent.
    public func deleteFolder(_ id: String) async throws {
        try await api { _ = try await client.deleteListFoldersId(path: .init(id: id), query: .init(contents: .keep)).noContent }
    }

    public func connections(_ listID: String? = nil) async throws -> [(id: String, from: String, to: String, label: String?)] {
        try await api {
            (try json(try await client.getListConnections(query: .init(listId: listID)).ok.body.json)["data"]?.arrayValue ?? []).map {
                ($0["id"]?.stringValue ?? "", $0["from_list_id"]?.stringValue ?? "", $0["to_list_id"]?.stringValue ?? "", $0["label"]?.stringValue)
            }
        }
    }

    public func connect(from: String, to: String, label: String?) async throws {
        try await api {
            var body: [String: JSONValue] = ["from_list_id": .string(from), "to_list_id": .string(to)]
            if let label, !label.isEmpty { body["label"] = .string(label) }
            _ = try await client.postListConnections(body: .json(try payload(.object(body)))).created
        }
    }

    public func disconnect(_ connectionID: String) async throws {
        try await api { _ = try await client.deleteListConnectionsId(path: .init(id: connectionID)).noContent }
    }

    public func graph() async throws -> JSONValue {
        try await api { try json(try await client.getListsGraph().ok.body.json) }
    }

    /// Imports a CSV/TSV upload into an owned list (all-or-nothing), mapping columns to field keys.
    public func importRows(_ id: String, mediaID: String, mapping: [String: String]) async throws -> String {
        try await api {
            let body: JSONValue = ["media_id": .string(mediaID), "mapping": .object(mapping.mapValues(JSONValue.string))]
            return try json(try await client.postListsIdImport(path: .init(id: id), body: .json(try payload(body))).accepted.body.json)["import_id"]?.stringValue ?? ""
        }
    }

    /// Small lists come back inline as text; large ones become an export job (returns its ID).
    public func export(_ id: String, format: String) async throws -> (text: String?, jobID: String?) {
        try await api {
            let output = try await client.getListsIdExport(path: .init(id: id), query: .init(format: .init(rawValue: format)))
            switch output {
            case .ok(let ok):
                // CSV, JSON and Markdown all arrive as one documented body (A-24 style labelling).
                guard case .csv(let body) = ok.body else { return (nil, nil) }
                return (String(decoding: try await Data(collecting: body, upTo: 50 * 1_048_576), as: UTF8.self), nil)
            case .accepted(let accepted):
                return (nil, try json(try accepted.body.json)["export_id"]?.stringValue)
            default:
                _ = try output.ok
                return (nil, nil)
            }
        }
    }

    public func repositoryOrgs() async throws -> [String] {
        try await api {
            (try json(try await client.getIntegrationsGithubOrgs().ok.body.json)["data"]?.arrayValue ?? []).compactMap { $0["login"]?.stringValue ?? $0["name"]?.stringValue }
        }
    }

    public func repositories(org: String?) async throws -> [GitHubRepoItem] {
        try await api {
            (try json(try await client.getIntegrationsGithubRepos(query: .init(org: org)).ok.body.json)["data"]?.arrayValue ?? []).map {
                GitHubRepoItem(owner: $0["owner"]?.stringValue ?? "", name: $0["name"]?.stringValue ?? "", fullName: $0["full_name"]?.stringValue ?? "",
                               isPrivate: $0["private"]?.boolValue ?? false, hasIssues: $0["has_issues"]?.boolValue ?? true)
            }
        }
    }

    /// A list mirroring a repository's issues (fixed field set; the first sync is queued).
    public func createRepositoryList(title: String, owner: String, repo: String, visibility: String, folderID: String?) async throws -> ListItem {
        try await api {
            let source: JSONValue = ["type": "github", "owner": .string(owner), "repo": .string(repo)]
            var body: [String: JSONValue] = ["title": .string(title), "visibility": .string(visibility)]
            if let folderID { body["folder_id"] = .string(folderID) }
            // The generated body can't hold `source` (its `type` is a `const`), so it goes on the wire as a patch (A-26).
            return try await withBodyPatch(["source": source]) {
                try ListItem(json(try await client.postLists(body: .json(try payload(.object(body)))).created.body.json))
            }
        }
    }

    public func refreshFromGitHub(_ id: String) async throws {
        try await api { _ = try await client.postListsIdSync(path: .init(id: id)).accepted }
    }
}

public extension Session {
    var lists: ListService { ListService(client: client) }
}
