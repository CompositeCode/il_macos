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

    init(_ v: JSONValue) {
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
        fields = (v["fields"]?.arrayValue ?? []).map(FieldItem.init)
    }

    public var schemaETag: String { "W/\"\(schemaVersion)\"" }
    public var canEditRows: Bool { ["editor", "manager", "owner"].contains(myRole ?? "owner") }
    public var canManage: Bool { ["manager", "owner"].contains(myRole ?? "owner") }
}

/// A field in a list's schema (8.4).
public struct FieldItem: Identifiable, Hashable, Sendable {
    public struct Option: Hashable, Sendable { public var value: String; public var label: String; public var color: String? }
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
    public var raw: JSONValue
    public var id: String { key }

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

    init(_ v: JSONValue) {
        id = v["id"]?.stringValue ?? ""
        name = v["name"]?.stringValue ?? ""
        kind = v["kind"]?.stringValue ?? "table"
        scope = v["scope"]?.stringValue ?? "personal"
        isDefault = v["is_default"]?.boolValue ?? false
        config = v["config"] ?? [:]
    }

    public var sort: String? { config["sort"]?.stringValue ?? config["sort"]?["key"].flatMap { key in
        key.stringValue.map { "\($0):\(config["sort"]?["direction"]?.stringValue ?? "asc")" } } }
    public var filter: JSONValue? { config["filter"].flatMap { $0.isNull ? nil : $0 } }
    public var groupBy: String? { config["group_by"]?.stringValue }
    public var dateField: String? { config["date_field"]?.stringValue }
    public var coverField: String? { config["cover_field"]?.stringValue }
    public var hiddenFields: [String] { config["hidden_fields"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
}

public struct ListFolderItem: Identifiable, Hashable, Sendable {
    public var id: String, name: String, parentID: String?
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
            try ListItem(json(try await client.getListsId(path: .init(id: id), query: .init(expand: "fields,views,owner,my_role")).ok.body.json))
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
            var body: [String: JSONValue] = ["title": .string(title), "visibility": .string(visibility), "fields": .array(ordered)]
            if let description, !description.isEmpty { body["description"] = .string(description) }
            if let folderID { body["folder_id"] = .string(folderID) }
            if let parentListID { body["parent_list_id"] = .string(parentListID) }
            if let templateID { body["template_id"] = .string(templateID) }
            // Initial rows are plain `{key: value}` objects, validated all or nothing.
            if !rows.isEmpty { body["initial_rows"] = .array(rows.map { $0["data"] ?? $0 }) }
            return try ListItem(json(try await client.postLists(body: .json(try payload(.object(body)))).created.body.json))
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

    public func templates() async throws -> [(id: String, name: String, description: String?, scope: String, fields: [FieldItem])] {
        try await api {
            let value = try json(try await client.getListTemplates().ok.body.json)
            return (value["data"]?.arrayValue ?? []).map {
                ($0["id"]?.stringValue ?? "", $0["name"]?.stringValue ?? "", $0["description"]?.stringValue,
                 $0["scope"]?.stringValue ?? "builtin", ($0["fields"]?.arrayValue ?? []).map(FieldItem.init))
            }
        }
    }

    // MARK: Fields (manager+, If-Match schema version)

    public func fields(_ id: String, includeArchived: Bool = false) async throws -> [FieldItem] {
        try await api {
            let value = try json(try await client.getListsIdFields(path: .init(id: id), query: .init(includeArchived: includeArchived ? "true" : nil)).ok.body.json)
            return (value["data"]?.arrayValue ?? value["fields"]?.arrayValue ?? []).map(FieldItem.init)
        }
    }

    public func addField(_ id: String, _ field: JSONValue, schemaETag: String) async throws -> FieldItem {
        try await api {
            FieldItem(try json(try await client.postListsIdFields(path: .init(id: id), headers: .init(ifMatch: schemaETag), body: .json(try payload(field))).created.body.json))
        }
    }

    /// Changes a field. With `dryRun`, returns how many rows wouldn't fit a new type ("Check rows").
    public func updateField(_ id: String, key: String, _ changes: JSONValue, schemaETag: String, dryRun: Bool = false) async throws -> (failing: Int, rows: [String]) {
        try await api {
            let output = try await client.patchListsIdFieldsKey(path: .init(id: id, key: key), query: .init(dryRun: dryRun ? "true" : nil),
                                                                headers: .init(ifMatch: schemaETag), body: .json(try payload(changes)))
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

    /// Edits a row with If-Match; a conflicting edit returns the per-field conflicts instead of throwing.
    public func updateRow(_ listID: String, _ row: RowItem, changes: [String: JSONValue]) async throws -> RowSaveResult {
        do {
            let expect = changes.keys.reduce(into: [String: JSONValue]()) { $0[$1] = row.data[$1] ?? .null }
            let body: JSONValue = ["changes": .object(changes), "expect": .object(expect)]
            let saved = try await client.patchListsIdRowsRowId(path: .init(id: listID, rowId: row.id), headers: .init(ifMatch: row.etag),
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

    public func deleteRows(_ listID: String, ids: [String]) async throws {
        try await api { _ = try await client.postListsIdRowsBatchDelete(path: .init(id: listID), body: .json(try payload(["row_ids": .array(ids.map(JSONValue.string))]))).ok }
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
        try await api { (try json(try await client.getListsIdViews(path: .init(id: id)).ok.body.json)["data"]?.arrayValue ?? []).map(ViewItem.init) }
    }

    public func createView(_ id: String, name: String, kind: String, shared: Bool, config: JSONValue = [:]) async throws -> ViewItem {
        try await api {
            let body: JSONValue = ["name": .string(name), "kind": .string(kind), "scope": .string(shared ? "shared" : "personal"), "config": config]
            return ViewItem(try json(try await client.postListsIdViews(path: .init(id: id), body: .json(try payload(body))).created.body.json))
        }
    }

    public func updateView(_ id: String, viewID: String, _ changes: [String: JSONValue]) async throws -> ViewItem {
        try await api { ViewItem(try json(try await client.patchListsIdViewsViewId(path: .init(id: id, viewId: viewID), body: .json(try payload(.object(changes)))).ok.body.json)) }
    }

    public func deleteView(_ id: String, viewID: String) async throws {
        try await api { _ = try await client.deleteListsIdViewsViewId(path: .init(id: id, viewId: viewID)).noContent }
    }

    public func forkView(_ id: String, viewID: String) async throws -> ViewItem {
        try await api { ViewItem(try json(try await client.postListsIdViewsViewIdFork(path: .init(id: id, viewId: viewID)).created.body.json)) }
    }

    public func setDefaultView(_ id: String, viewID: String) async throws {
        try await api { _ = try await client.putListsIdViewsPrefs(path: .init(id: id), body: .json(try payload(["default_view_id": .string(viewID)]))).noContent }
    }

    // MARK: Folders, connections, import/export, GitHub

    public func folders() async throws -> [ListFolderItem] {
        try await api {
            (try json(try await client.getListFolders().ok.body.json)["data"]?.arrayValue ?? []).map {
                ListFolderItem(id: $0["id"]?.stringValue ?? "", name: $0["name"]?.stringValue ?? "", parentID: $0["parent_id"]?.stringValue)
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

    public func refreshFromGitHub(_ id: String) async throws {
        try await api { _ = try await client.postListsIdSync(path: .init(id: id)).accepted }
    }
}

public extension Session {
    var lists: ListService { ListService(client: client) }
}
