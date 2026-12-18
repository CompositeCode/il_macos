import Foundation
import ILCore

/// Lists, fields, rows, views, folders and connections for the mock API.
final class MockListStore: @unchecked Sendable {
    struct List {
        var id: String, owner: String, title: String, description: String?
        var folderID: String?, parentID: String?, visibility = "private", schemaVersion = 1
        var fields: [JSONValue], deleted = false, createdAt: Date, source = "local"
    }
    struct Row {
        var id: String, listID: String, data: [String: JSONValue], version = 1, position: Double
        var history: [[String: JSONValue]] = [], deleted = false, updatedAt: Date
    }
    struct View { var id: String, listID: String, name: String, kind: String, scope: String, owner: String?, isDefault = false, config: JSONValue = [:] }
    var lists: [String: List] = [:]
    var rows: [String: Row] = [:]
    var views: [String: View] = [:]
    var folders: [String: (name: String, parent: String?, owner: String)] = [:]
    var connections: [String: (from: String, to: String, label: String?)] = [:]
    var comments: [String: [(id: String, author: String, body: String, at: Date)]] = [:]
    var templates: [String: (name: String, owner: String, fields: [JSONValue], rows: [JSONValue])] = [:]
    /// `"<user>>listID"` → default view ID (`PUT …/views/prefs`).
    var defaultViews: [String: String] = [:]
    /// Row ID → user IDs who added / edited it (contributors).
    var contributions: [String: (added: String?, editors: [String])] = [:]
    var seeded = false
}

extension MockInterlinedList {
    // MARK: Seed

    private func seedLists() {
        guard !lists.seeded, let ada = state.user(handleOrID: "ada") else { return }
        lists.seeded = true
        let folder = state.ids.next("lf")
        lists.folders[folder] = ("Reading", nil, ada.id)
        let fields: [JSONValue] = [
            ["key": "title", "label": "Title", "type": "text", "required": true, "display_order": 0, "hidden": false],
            ["key": "author", "label": "Author", "type": "text", "required": false, "display_order": 1, "hidden": false],
            ["key": "status", "label": "Status", "type": "select", "required": false, "display_order": 2, "hidden": false,
             "options": [["value": "todo", "label": "To read"], ["value": "reading", "label": "Reading"], ["value": "done", "label": "Done"]]],
            ["key": "rating", "label": "Rating", "type": "rating", "required": false, "display_order": 3, "hidden": false],
            ["key": "finished", "label": "Finished", "type": "date", "required": false, "display_order": 4, "hidden": false],
        ]
        let id = addList(owner: ada.id, title: "Reading log", fields: fields, folder: folder)
        let books: [(String, String, String, Int)] = [
            ("Sketch of the Analytical Engine", "Menabrea", "done", 5), ("On the Connexion of the Physical Sciences", "Somerville", "reading", 4),
            ("Mechanism of the Heavens", "Somerville", "todo", 0), ("Passages from the Life of a Philosopher", "Babbage", "done", 3),
        ]
        for (title, author, status, rating) in books {
            addRow(id, ["title": .string(title), "author": .string(author), "status": .string(status), "rating": .number(Double(rating))])
        }
        let table = state.ids.next("lv")
        lists.views[table] = .init(id: table, listID: id, name: "All books", kind: "table", scope: "shared", owner: nil, isDefault: true)
        let board = state.ids.next("lv")
        lists.views[board] = .init(id: board, listID: id, name: "By status", kind: "kanban", scope: "shared", owner: nil, config: ["group_by": "status"])
        let tpl = state.ids.next("lt")
        lists.templates[tpl] = ("Task tracker", ada.id, [
            ["key": "task", "label": "Task", "type": "text", "required": true, "display_order": 0, "hidden": false],
            ["key": "done", "label": "Done", "type": "boolean", "required": false, "display_order": 1, "hidden": false],
        ], [["task": "Write the spec", "done": true]])
    }

    @discardableResult
    func addList(owner: String, title: String, fields: [JSONValue], folder: String? = nil, parent: String? = nil) -> String {
        let id = state.ids.next("l")
        lists.lists[id] = .init(id: id, owner: owner, title: title, description: nil, folderID: folder, parentID: parent, fields: fields, createdAt: state.tick())
        return id
    }

    @discardableResult
    func addRow(_ listID: String, _ data: [String: JSONValue]) -> String {
        let id = state.ids.next("r")
        let position = (lists.rows.values.filter { $0.listID == listID }.map(\.position).max() ?? 0) + 1
        lists.rows[id] = .init(id: id, listID: listID, data: data, position: position, updatedAt: state.tick())
        return id
    }

    // MARK: Routes

    /// List routes. Runs under `state.lock`.
    func handleLists(_ call: MockCall, me: String) -> MockReply? {
        seedLists()
        let listID = call.segment(after: "lists")
        if call.segments.count > 3, call.segments[1] == "lists" || call.segments[1] == "list-folders",
           ["access", "grants", "invites", "links", "watch"].contains(call.segments[3]) {
            return sharing(call, me: me)
        }
        switch call.operationID {
        case "getLists":
            let scope = call.query["scope"] ?? "mine"
            let q = call.query["q"]?.lowercased()
            let items = lists.lists.values.filter { list in
                let mine = list.owner == me
                let role = listRole(list, me)
                let visible: Bool = switch scope {
                case "trash": mine && list.deleted
                case "mine": !list.deleted && mine
                case "shared": !list.deleted && !mine && grantRole(me, type: "list", id: list.id) != nil
                case "watching": !list.deleted && docs.watches["\(me)>\(list.id)"] != nil
                default: !list.deleted && role != "none"
                }
                return visible && (call.query["folder_id"] == nil || list.folderID == call.query["folder_id"]) && (q == nil || list.title.lowercased().contains(q!))
            }.sorted { $0.createdAt < $1.createdAt }.map { listJSON($0, me: me) }
            return .ok(state.page(items, cursor: call.query["cursor"], limit: 100))
        case "postLists":
            guard ownedCount(me) < 1 || state.users[me]?.plan == "standard" else {
                return .error(403, "plan_required", "The Free plan includes 1 list. Upgrade to create more.")
            }
            var fields = call.body?["fields"]?.arrayValue ?? []
            var rows: [JSONValue] = call.body?["initial_rows"]?.arrayValue ?? []
            if let template = call.string("template_id"), let tpl = lists.templates[template] {
                fields = tpl.fields
                rows = tpl.rows.map { ["data": $0] }
            }
            // Stored fields carry every Field property the contract requires.
            fields = fields.enumerated().map { offset, field in
                guard case .object(var object) = field else { return field }
                object["required"] = object["required"] ?? false
                object["hidden"] = object["hidden"] ?? false
                object["display_order"] = object["display_order"] ?? .number(Double(offset))
                return .object(object)
            }
            // A GitHub-backed list mirrors a repository's issues with a fixed field set.
            let github = call.body?["source"]?["type"]?.stringValue == "github"
            if github { fields = Self.gitHubIssueFields }
            let id = addList(owner: me, title: call.string("title") ?? "Untitled", fields: fields,
                             folder: call.string("folder_id"), parent: call.string("parent_list_id"))
            if github { lists.lists[id]?.source = "github" }
            lists.lists[id]?.description = call.string("description")
            lists.lists[id]?.visibility = call.string("visibility") ?? "private"
            for row in rows { addRow(id, row["data"]?.objectValue ?? row.objectValue ?? [:]) }
            let view = state.ids.next("lv")
            lists.views[view] = .init(id: view, listID: id, name: "Table", kind: "table", scope: "shared", owner: nil, isDefault: true)
            return .created(listJSON(lists.lists[id]!, me: me))
        case "getListsId":
            guard let list = visibleList(listID, me) else { return .notFound }
            return .ok(listJSON(list, me: me, expanded: true, expand: Set((call.query["expand"] ?? "fields,my_role").split(separator: ",").map(String.init))))
        case "patchListsId":
            guard let listID, let current = lists.lists[listID], Self.rank(listRole(current, me)) >= Self.rank("manager") else {
                return .error(403, "forbidden", "Only managers can change this.")
            }
            for key in ["title", "description", "folder_id", "parent_list_id", "visibility"] {
                guard let value = call.body?[key] else { continue }
                switch key {
                case "title": lists.lists[listID]?.title = value.stringValue ?? ""
                case "description": lists.lists[listID]?.description = value.stringValue
                case "folder_id": lists.lists[listID]?.folderID = value.stringValue
                case "parent_list_id": lists.lists[listID]?.parentID = value.stringValue
                default: lists.lists[listID]?.visibility = value.stringValue ?? "private"
                }
            }
            return .ok(listJSON(lists.lists[listID]!, me: me))
        case "deleteListsId":
            guard let listID, lists.lists[listID]?.owner == me else { return .error(403, "forbidden", "Only the owner can delete this list.") }
            lists.lists[listID]?.deleted = true
            return .noContent
        case "postListsIdRestore":
            guard let listID, lists.lists[listID]?.owner == me else { return .notFound }
            lists.lists[listID]?.deleted = false
            return .ok(listJSON(lists.lists[listID]!, me: me))
        case "postListsIdDuplicate":
            guard let source = visibleList(listID, me) else { return .notFound }
            let id = addList(owner: me, title: call.string("title") ?? "\(source.title) copy", fields: source.fields, folder: source.folderID)
            if call.body?["include_rows"]?.boolValue ?? true {
                for row in lists.rows.values.filter({ $0.listID == source.id && !$0.deleted }).sorted(by: { $0.position < $1.position }) { addRow(id, row.data) }
            }
            return .created(listJSON(lists.lists[id]!, me: me))
        case "postListsIdTransfer":
            guard let listID, lists.lists[listID]?.owner == me, let to = state.user(handleOrID: call.string("handle") ?? call.string("to_user_id") ?? "") else { return .notFound }
            lists.lists[listID]?.owner = to.id
            return .ok(listJSON(lists.lists[listID]!, me: me))
        case "postListsIdSaveAsTemplate":
            guard let list = visibleList(listID, me) else { return .notFound }
            let id = state.ids.next("lt")
            let sample = lists.rows.values.filter { $0.listID == list.id }.prefix(10).map { JSONValue.object($0.data) }
            lists.templates[id] = (call.string("name") ?? list.title, me, list.fields, call.body?["include_rows"]?.boolValue == true ? Array(sample) : [])
            return .created(templateJSON(id))
        case "getListTemplates":
            return .ok(["data": .array(lists.templates.keys.sorted().map(templateJSON))])

        // Fields
        case "getListsIdFields":
            guard let list = visibleList(listID, me) else { return .notFound }
            let all = call.query["include_archived"] == "true"
            return .ok(["data": .array(list.fields.filter { all || ($0["archived_at"]?.isNull ?? true) }), "schema_version": .number(Double(list.schemaVersion))])
        case "postListsIdFields":
            guard let listID, let check = schemaCheck(call, listID) else { return .error(428, "precondition_required", "Send If-Match.") }
            if let conflict = check { return conflict }
            guard let key = call.string("key"), !(lists.lists[listID]?.fields.contains { $0["key"]?.stringValue == key } ?? true) else {
                return .error(422, "validation_failed", "Each field key must be unique.")
            }
            var field = call.body?.objectValue ?? [:]
            field["display_order"] = .number(Double(lists.lists[listID]?.fields.count ?? 0))
            field["required"] = field["required"] ?? false
            field["hidden"] = field["hidden"] ?? false
            lists.lists[listID]?.fields.append(.object(field))
            lists.lists[listID]?.schemaVersion += 1
            return .created(.object(field)).with(event: "schema.changed", on: "list/\(listID)")
        case "patchListsIdFieldsKey":
            guard let listID, let key = call.segment(after: "fields"), let index = fieldIndex(listID, key) else { return .notFound }
            guard let check = schemaCheck(call, listID) else { return .error(428, "precondition_required", "Send If-Match.") }
            if let conflict = check { return conflict }
            let newType = call.string("type")
            var failing: [String] = []
            if let newType, newType == "number" || newType == "rating" || newType == "currency" {
                failing = lists.rows.values.filter { $0.listID == listID && !$0.deleted }.filter { row in
                    guard let value = row.data[key], !value.isNull else { return false }
                    if case .number = value { return false }
                    return Double(value.stringValue ?? "") == nil
                }.map(\.id).sorted()
            }
            var field = lists.lists[listID]!.fields[index].objectValue ?? [:]
            if call.query["dry_run"] != "true" {
                for (k, v) in call.body?.objectValue ?? [:] where k != "key" { field[k] = v }
                lists.lists[listID]?.fields[index] = .object(field)
                lists.lists[listID]?.schemaVersion += 1
            }
            let result: JSONValue = ["field": .object(field), "failing_count": .number(Double(failing.count)), "failing_rows": .array(failing.map(JSONValue.string))]
            if call.query["dry_run"] == "true" {
                guard case .object(var dry) = result else { return .ok(result) }
                dry["dry_run"] = true
                return .ok(.object(dry))
            }
            return MockReply.ok(result).with(event: "schema.changed", on: "list/\(listID)",
                                             data: ["schema_version": .number(Double(lists.lists[listID]?.schemaVersion ?? 1)), "list_id": .string(listID)])
        case "deleteListsIdFieldsKey", "postListsIdFieldsKeyRestore":
            guard let listID, let key = call.segment(after: "fields"), let index = fieldIndex(listID, key) else { return .notFound }
            let archive = call.operationID.hasPrefix("delete")
            guard var field = lists.lists[listID]?.fields[index].objectValue else { return .notFound }
            field["archived_at"] = archive ? state.iso(state.now) : nil
            lists.lists[listID]?.fields[index] = .object(field)
            lists.lists[listID]?.schemaVersion += 1
            let event: JSONValue = ["schema_version": .number(Double(lists.lists[listID]?.schemaVersion ?? 1)), "list_id": .string(listID)]
            return (archive ? MockReply.noContent : MockReply.ok(.object(field))).with(event: "schema.changed", on: "list/\(listID)", data: event)
        case "putListsIdFieldsOrder":
            guard let listID, let keys = call.body?["keys"]?.arrayValue?.compactMap(\.stringValue) else { return .notFound }
            var fields = lists.lists[listID]?.fields ?? []
            fields.sort { (keys.firstIndex(of: $0["key"]?.stringValue ?? "") ?? 999) < (keys.firstIndex(of: $1["key"]?.stringValue ?? "") ?? 999) }
            lists.lists[listID]?.fields = fields.enumerated().map { offset, field in
                var copy = field.objectValue ?? [:]
                copy["display_order"] = .number(Double(offset))
                return .object(copy)
            }
            lists.lists[listID]?.schemaVersion += 1
            return .ok(["data": .array(lists.lists[listID]!.fields)])

        // Rows
        case "getListsIdRows":
            guard let list = visibleList(listID, me) else { return .notFound }
            var rows = lists.rows.values.filter { $0.listID == list.id && !$0.deleted }
            if let viewID = call.query["view_id"], let filter = lists.views[viewID]?.config["filter"], !filter.isNull {
                rows = rows.filter { Self.matches(filter, $0.data) }
            }
            if let filterText = call.query["filter"], let filter = JSONValue.parse(filterText) { rows = rows.filter { Self.matches(filter, $0.data) } }
            if let q = call.query["q"]?.lowercased(), !q.isEmpty {
                rows = rows.filter { row in row.data.values.contains { RowItem(["data": ["v": $0]]).text("v").lowercased().contains(q) } }
            }
            if let sort = call.query["sort"] {
                let parts = sort.split(separator: ":").map(String.init)
                let key = parts[0], desc = parts.count > 1 && parts[1] == "desc"
                rows.sort { a, b in
                    let x = Self.sortKey(key == "position" ? .number(a.position) : a.data[key]), y = Self.sortKey(key == "position" ? .number(b.position) : b.data[key])
                    return desc ? x > y : x < y
                }
            } else {
                rows.sort { $0.position < $1.position }
            }
            // Numbered pages: `offset` (≤ 10,000) unless a cursor is sent; `page.total` is capped at 10,000 (A-27).
            if let offset = call.int("offset"), offset > Self.maxRowOffset {
                return .error(422, "validation_failed", "offset must be 10000 or less.")
            }
            let start = call.query["cursor"] ?? call.query["offset"]
            guard case .object(var page) = state.page(rows.map(rowJSON), cursor: start, limit: min(call.int("limit") ?? 100, 100)) else { return nil }
            if call.query["include"]?.split(separator: ",").contains("total") ?? true, case .object(var info) = page["page"] {
                info["total"] = .number(Double(min(rows.count, Self.totalCap)))
                page["page"] = .object(info)
            }
            return .ok(.object(page))
        case "getListsIdRowsRowId":
            guard let rowID = call.segment(after: "rows"), let row = lists.rows[rowID], row.listID == listID, !row.deleted else { return .notFound }
            return .ok(rowJSON(row))
        case "postListsIdRows":
            guard let listID, let list = visibleList(listID, me) else { return .notFound }
            let data = call.body?["data"]?.objectValue ?? [:]
            for field in list.fields where field["required"]?.boolValue == true {
                let key = field["key"]?.stringValue ?? ""
                if data[key] == nil || data[key] == .null || data[key]?.stringValue == "" {
                    return MockReply(status: 422, body: ["error": ["code": "validation_failed", "message": "Fill in the required fields.",
                                                                   "details": ["fields": [key: "Required"]]]])
                }
            }
            let id = addRow(listID, data)
            lists.contributions[id] = (me, [])
            return .created(rowJSON(lists.rows[id]!)).with(event: "row.created", on: "list/\(listID)", data: ["row_id": .string(id), "version": 1])
        case "postListsIdRowsBatch":
            guard let listID, visibleList(listID, me) != nil else { return .notFound }
            let rows = call.body?["rows"]?.arrayValue ?? []
            guard rows.count <= 500 else { return .error(422, "validation_failed", "Up to 500 rows at a time.") }
            // All or nothing: every row must have the required fields.
            let required = (lists.lists[listID]?.fields ?? []).filter { $0["required"]?.boolValue == true && ($0["archived_at"]?.isNull ?? true) }
            for (index, row) in rows.enumerated() {
                let data = row["data"]?.objectValue ?? [:]
                for field in required {
                    let key = field["key"]?.stringValue ?? ""
                    if data[key] == nil || data[key] == .null || data[key]?.stringValue == "" {
                        return MockReply(status: 422, body: ["error": ["code": "validation_failed", "message": .string("Row \(index + 1): fill in the required fields."),
                                                                       "details": ["fields": .object([key: "Required"]), "row": .number(Double(index))]]])
                    }
                }
            }
            let ids = rows.map { addRow(listID, $0["data"]?.objectValue ?? [:]) }
            for id in ids { lists.contributions[id] = (me, []) }
            return .created(["count": .number(Double(ids.count)), "data": .array(ids.compactMap { lists.rows[$0] }.map(rowJSON))])
                .with(event: "row.created", on: "list/\(listID)", data: ["row_ids": .array(ids.map(JSONValue.string)), "count": .number(Double(ids.count))])
        case "patchListsIdRowsRowId":
            guard let listID, let rowID = call.segment(after: "rows"), var row = lists.rows[rowID] else { return .notFound }
            let changes = call.body?["changes"]?.objectValue ?? [:]
            let expect = call.body?["expect"]?.objectValue ?? [:]
            let sentVersion = Int((call.headers["if-match"] ?? "").filter(\.isNumber)) ?? row.version
            if sentVersion != row.version {
                let conflicts = changes.keys.sorted().filter { key in (row.data[key] ?? .null) != (expect[key] ?? .null) }
                if !conflicts.isEmpty {
                    return MockReply(status: 409, body: ["error": ["code": "version_conflict", "message": "Someone else changed this row.",
                        "details": ["conflicts": .array(conflicts.map { ["key": .string($0), "base": expect[$0] ?? nil, "mine": changes[$0] ?? nil, "theirs": row.data[$0] ?? nil] }),
                                    "current": rowJSON(row)]]])
                }
            }
            row.history.append(row.data)
            for (key, value) in changes { if value.isNull { row.data.removeValue(forKey: key) } else { row.data[key] = value } }
            row.version += 1
            row.updatedAt = state.tick()
            lists.rows[rowID] = row
            lists.contributions[rowID, default: (nil, [])].editors.append(me)
            return .ok(rowJSON(row)).with(event: "row.updated", on: "list/\(listID)",
                                          data: ["row_id": .string(rowID), "version": .number(Double(row.version)), "changed_keys": .array(changes.keys.sorted().map(JSONValue.string))])
        case "deleteListsIdRowsRowId":
            guard let listID, let rowID = call.segment(after: "rows"), let row = lists.rows[rowID], !row.deleted else { return .notFound }
            lists.rows[rowID]?.deleted = true
            lists.rows[rowID]?.version += 1
            return MockReply.noContent.with(event: "row.deleted", on: "list/\(listID)", data: ["row_id": .string(rowID), "version": .number(Double(row.version + 1))])
        case "postListsIdRowsBatchDelete":
            guard let listID else { return .notFound }
            let ids = call.body?["row_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard ids.count <= 500 else { return .error(422, "validation_failed", "Up to 500 rows at a time.") }
            // All or nothing: every row must exist in this list.
            guard ids.allSatisfy({ lists.rows[$0]?.listID == listID && lists.rows[$0]?.deleted == false }) else { return .notFound }
            for id in ids { lists.rows[id]?.deleted = true; lists.rows[id]?.version += 1 }
            return MockReply.ok(["row_ids": .array(ids.map(JSONValue.string)), "count": .number(Double(ids.count))])
                .with(event: "row.deleted", on: "list/\(listID)", data: ["row_ids": .array(ids.map(JSONValue.string)), "count": .number(Double(ids.count))])
        case "postListsIdRowsRowIdRestore":
            guard let listID, let rowID = call.segment(after: "rows"), lists.rows[rowID] != nil else { return .notFound }
            lists.rows[rowID]?.deleted = false
            lists.rows[rowID]?.version += 1
            return MockReply.ok(rowJSON(lists.rows[rowID]!))
                .with(event: "row.created", on: "list/\(listID)", data: ["row_id": .string(rowID), "version": .number(Double(lists.rows[rowID]!.version))])
        case "putListsIdRowsRowIdPosition":
            guard let listID, let rowID = call.segment(after: "rows"), lists.rows[rowID] != nil else { return .notFound }
            let siblings = lists.rows.values.filter { $0.listID == listID && !$0.deleted && $0.id != rowID }.sorted { $0.position < $1.position }
            if let after = call.string("after_id"), let index = siblings.firstIndex(where: { $0.id == after }) {
                let next = index + 1 < siblings.count ? siblings[index + 1].position : siblings[index].position + 2
                lists.rows[rowID]?.position = (siblings[index].position + next) / 2
            } else if let before = call.string("before_id"), let index = siblings.firstIndex(where: { $0.id == before }) {
                let prev = index > 0 ? siblings[index - 1].position : siblings[index].position - 2
                lists.rows[rowID]?.position = (siblings[index].position + prev) / 2
            }
            lists.rows[rowID]?.version += 1
            return .ok(rowJSON(lists.rows[rowID]!)).with(event: "row.moved", on: "list/\(listID)", data: ["row_id": .string(rowID)])
        case "getListsIdRowsRowIdHistory":
            guard let rowID = call.segment(after: "rows"), let row = lists.rows[rowID] else { return .notFound }
            let items: [JSONValue] = row.history.enumerated().reversed().map { offset, data in
                ["id": .string("\(rowID)_h\(offset + 1)"), "version": .number(Double(offset + 1)), "op": "update",
                 "actor": ["id": .string(me), "handle": .string(state.users[me]?.handle ?? "")],
                 "diff": ["before": .object(data), "after": .object(offset + 1 < row.history.count ? row.history[offset + 1] : row.data), "snapshot": .object(data)],
                 "created_at": state.iso(row.updatedAt)]
            }
            return .ok(["data": .array(items), "page": ["next_cursor": nil, "has_more": false]])
        case "postListsIdRowsRowIdHistoryVersionRestore":
            guard let rowID = call.segment(after: "rows"), var row = lists.rows[rowID],
                  let version = call.segment(after: "history").flatMap(Int.init), version >= 1, version <= row.history.count else { return .notFound }
            row.history.append(row.data)
            row.data = row.history[version - 1]
            row.version += 1
            lists.rows[rowID] = row
            return MockReply.ok(rowJSON(row)).with(event: "row.updated", on: "list/\(call.segment(after: "lists") ?? "")",
                                                   data: ["row_id": .string(rowID), "version": .number(Double(row.version))])
        case "getListsIdRowsRowIdComments":
            guard let rowID = call.segment(after: "rows") else { return .notFound }
            return .ok(["data": .array((lists.comments[rowID] ?? []).map { commentJSON($0) })])
        case "postListsIdRowsRowIdComments":
            guard let rowID = call.segment(after: "rows") else { return .notFound }
            let comment = (id: state.ids.next("rc"), author: me, body: call.string("body") ?? "", at: state.tick())
            lists.comments[rowID, default: []].append(comment)
            return .created(commentJSON(comment))
        case "patchListsIdRowsRowIdCommentsCommentId":
            guard let rowID = call.segment(after: "rows"), let index = lists.comments[rowID]?.firstIndex(where: { $0.id == call.segment(after: "comments") }) else { return .notFound }
            guard lists.comments[rowID]![index].author == me else { return .error(403, "forbidden", "You can only edit your own comments.") }
            lists.comments[rowID]![index].body = call.string("body") ?? lists.comments[rowID]![index].body
            return .ok(commentJSON(lists.comments[rowID]![index]))
        case "getListsIdContributors":
            guard let list = visibleList(listID, me) else { return .notFound }
            var counts: [String: (edits: Int, added: Int)] = [:]
            for row in lists.rows.values where row.listID == list.id {
                guard let record = lists.contributions[row.id] else { continue }
                if let adder = record.added { counts[adder, default: (0, 0)].added += 1; counts[adder, default: (0, 0)].edits += 1 }
                for editor in record.editors { counts[editor, default: (0, 0)].edits += 1 }
            }
            let items: [JSONValue] = counts.sorted { $0.value.edits > $1.value.edits }.map { id, count in
                let user = state.users[id]
                return ["id": .string(id), "handle": .optional(user?.handle), "display_name": .optional(user?.displayName), "avatar_url": nil,
                        "inactive": false, "edits": .number(Double(count.edits)), "added": .number(Double(count.added)),
                        "edited": .number(Double(count.edits - count.added)), "last_contributed_at": state.iso(state.now)]
            }
            return .ok(["data": .array(items), "total": .number(Double(items.count))])
        case "deleteListsIdRowsRowIdCommentsCommentId":
            guard let rowID = call.segment(after: "rows") else { return .notFound }
            lists.comments[rowID]?.removeAll { $0.id == call.segment(after: "comments") }
            return .noContent

        // Views
        case "getListsIdViews":
            guard let listID else { return .notFound }
            let items = lists.views.values.filter { $0.listID == listID && ($0.scope == "shared" || $0.owner == me) }.sorted { $0.id < $1.id }
            let defaultView = lists.defaultViews["\(me)>\(listID)"] ?? items.first(where: \.isDefault)?.id
            return .ok(["data": .array(items.map(viewJSON)), "prefs": ["last_view_id": nil, "default_view_id": .optional(defaultView)]])
        case "postListsIdViews":
            guard let listID else { return .notFound }
            let id = state.ids.next("lv")
            lists.views[id] = .init(id: id, listID: listID, name: call.string("name") ?? "View", kind: call.string("kind") ?? "table",
                                    scope: call.string("scope") ?? "personal", owner: me, config: call.body?["config"] ?? [:])
            return .created(viewJSON(lists.views[id]!))
        case "patchListsIdViewsViewId":
            guard let viewID = call.segment(after: "views"), lists.views[viewID] != nil else { return .notFound }
            if let name = call.string("name") { lists.views[viewID]?.name = name }
            if let kind = call.string("kind") { lists.views[viewID]?.kind = kind }
            if let config = call.body?["config"] { lists.views[viewID]?.config = config }
            if let isDefault = call.body?["is_default"]?.boolValue {
                if isDefault, let list = lists.views[viewID]?.listID {
                    for key in lists.views.keys where lists.views[key]?.listID == list { lists.views[key]?.isDefault = false }
                }
                lists.views[viewID]?.isDefault = isDefault
            }
            return MockReply.ok(viewJSON(lists.views[viewID]!)).with(event: "view.changed", on: "list/\(listID ?? "")", data: ["view_id": .string(viewID)])
        case "deleteListsIdViewsViewId":
            let viewID = call.segment(after: "views") ?? ""
            lists.views[viewID] = nil
            return MockReply.noContent.with(event: "view.changed", on: "list/\(listID ?? "")", data: ["view_id": .string(viewID)])
        case "postListsIdViewsViewIdFork":
            guard let viewID = call.segment(after: "views"), let source = lists.views[viewID] else { return .notFound }
            let id = state.ids.next("lv")
            lists.views[id] = .init(id: id, listID: source.listID, name: "\(source.name) (mine)", kind: source.kind, scope: "personal", owner: me, config: source.config)
            return .created(viewJSON(lists.views[id]!))
        case "putListsIdViewsPrefs":
            guard let listID else { return .notFound }
            if let viewID = call.string("default_view_id") { lists.defaultViews["\(me)>\(listID)"] = viewID }
            return .noContent

        // Folders, connections, graph, import/export, GitHub
        case "getListFolders":
            return .ok(["data": .array(lists.folders.filter { $0.value.owner == me }.keys.sorted().map(folderJSON))])
        case "postListFolders":
            let name = call.string("name") ?? ""
            guard !name.isEmpty, name.count <= 80 else { return .error(422, "validation_failed", "Folder names are 1–80 characters.") }
            guard !lists.folders.values.contains(where: { $0.parent == call.string("parent_id") && $0.name == name && $0.owner == me }) else {
                return .error(422, "validation_failed", "There's already a folder with that name here.")
            }
            let id = state.ids.next("lf")
            lists.folders[id] = (call.string("name") ?? "Folder", call.string("parent_id"), me)
            return .created(folderJSON(id))
        case "patchListFoldersId":
            guard let id = call.segment(after: "list-folders"), lists.folders[id] != nil else { return .notFound }
            if let name = call.string("name") {
                guard !name.isEmpty, name.count <= 80 else { return .error(422, "validation_failed", "Folder names are 1–80 characters.") }
                let parent = lists.folders[id]?.parent
                guard !lists.folders.contains(where: { $0.key != id && $0.value.parent == parent && $0.value.name == name && $0.value.owner == me }) else {
                    return .error(422, "validation_failed", "There's already a folder with that name here.")
                }
                lists.folders[id]?.name = name
            }
            if let parent = call.body?["parent_id"] {
                lists.folders[id]?.parent = parent.stringValue
            }
            return .ok(folderJSON(id))
        case "deleteListFoldersId":
            guard let id = call.segment(after: "list-folders"), let folder = lists.folders[id] else { return .notFound }
            for key in lists.lists.keys where lists.lists[key]?.folderID == id { lists.lists[key]?.folderID = folder.parent }
            for key in lists.folders.keys where lists.folders[key]?.parent == id { lists.folders[key]?.parent = folder.parent }
            lists.folders[id] = nil
            return .noContent
        case "getListConnections":
            let filter = call.query["list_id"]
            let items = lists.connections.filter { filter == nil || $0.value.from == filter || $0.value.to == filter }.keys.sorted().map(connectionJSON)
            return .ok(["data": .array(items)])
        case "postListConnections":
            let id = state.ids.next("lc")
            lists.connections[id] = (call.string("from_list_id") ?? "", call.string("to_list_id") ?? "", call.string("label"))
            return .created(connectionJSON(id))
        case "deleteListConnectionsId":
            lists.connections[call.segment(after: "list-connections") ?? ""] = nil
            return .noContent
        case "getListsGraph":
            let mine = lists.lists.values.filter { $0.owner == me && !$0.deleted }
            let nodes: [JSONValue] = mine.map { list in
                ["id": .string(list.id), "title": .string(list.title), "parent_list_id": .optional(list.parentID), "folder_id": .optional(list.folderID),
                 "my_role": "owner", "row_count": .number(Double(lists.rows.values.filter { $0.listID == list.id && !$0.deleted }.count)),
                 "source": .string(list.source), "visibility": .string(list.visibility),
                 "fields": .array(list.fields.map { ["key": $0["key"] ?? "", "label": $0["label"] ?? "", "type": $0["type"] ?? "text"] })]
            }
            var edges: [JSONValue] = lists.connections.map { ["id": .string($0.key), "from": .string($0.value.from), "to": .string($0.value.to),
                                                              "label": .optional($0.value.label), "kind": "connection"] }
            edges += mine.compactMap { list in list.parentID.map { ["id": .string("p_\(list.id)"), "from": .string($0), "to": .string(list.id), "label": nil, "kind": "parent"] } }
            return .ok(["nodes": .array(nodes), "edges": .array(edges)])
        case "postListsIdImport":
            guard let listID, lists.lists[listID]?.owner == me else { return .error(403, "forbidden", "You can only import into lists you own.") }
            let mapping = call.body?["mapping"]?.objectValue ?? [:]
            for line in [["Imported A", "Someone"], ["Imported B", "Someone else"]] {
                var data: [String: JSONValue] = [:]
                for (index, column) in ["Title", "Author"].enumerated() {
                    if let key = mapping[column]?.stringValue { data[key] = .string(line[index]) }
                }
                addRow(listID, data)
            }
            let job = MockAccountStore.Job(id: state.ids.next("im"), status: "done", created: state.now, isExport: false)
            account.jobs[me, default: []].append(job)
            return MockReply(status: 202, body: ["import_id": .string(job.id), "status": "queued"])
                .with(event: "import.done", data: ["import_id": .string(job.id), "status": "done"])
        case "getListsIdExport":
            guard let list = visibleList(listID, me) else { return .notFound }
            let keys = list.fields.compactMap { $0["key"]?.stringValue }
            let rows = lists.rows.values.filter { $0.listID == list.id && !$0.deleted }.sorted { $0.position < $1.position }
            var csv = keys.joined(separator: ",") + "\n"
            for row in rows { csv += keys.map { RowItem(rowJSON(row)).text($0) }.joined(separator: ",") + "\n" }
            var reply = MockReply(status: 200, body: nil)
            reply.text = csv
            reply.contentType = "text/csv"
            return reply
        case "postListsIdSync":
            return MockReply(status: 202, body: ["status": "queued"]).with(event: "list.synced", on: "list/\(listID ?? "")")
        default:
            return nil
        }
    }

    // MARK: Helpers

    static let gitHubIssueFields: [JSONValue] = [
        ["key": "title", "label": "Title", "type": "text", "required": true, "display_order": 0, "hidden": false],
        ["key": "number", "label": "Number", "type": "number", "required": false, "display_order": 1, "hidden": false],
        ["key": "state", "label": "State", "type": "select", "required": false, "display_order": 2, "hidden": false,
         "options": [["value": "open", "label": "Open"], ["value": "closed", "label": "Closed"]]],
        ["key": "url", "label": "URL", "type": "url", "required": false, "display_order": 3, "hidden": false],
    ]

    static let maxRowOffset = 10_000
    static let totalCap = 10_000

    private func visibleList(_ id: String?, _ me: String) -> MockListStore.List? {
        guard let id, let list = lists.lists[id], !list.deleted || list.owner == me else { return nil }
        return listRole(list, me) == "none" ? nil : list
    }

    /// Owner, a grant on the list or its folder, or viewer of a non-private list.
    func listRole(_ list: MockListStore.List, _ me: String) -> String {
        if list.owner == me { return "owner" }
        var best = "none"
        for (type, id) in [("list", list.id), ("list_folder", list.folderID ?? "")] {
            if let role = grantRole(me, type: type, id: id), Self.rank(role) > Self.rank(best) { best = role }
        }
        if best == "none", list.visibility != "private" { best = "viewer" }
        return best
    }

    /// Sharing for `lists` and `list-folders`: (resource type, my role, owner, visibility).
    func listShareResource(_ kind: String, _ id: String, me: String) -> (String, String, String, String)? {
        seedLists()
        if kind == "lists" {
            guard let list = lists.lists[id], !list.deleted else { return nil }
            return ("list", listRole(list, me), list.owner, list.visibility)
        }
        guard let folder = lists.folders[id] else { return nil }
        let role = folder.owner == me ? "owner" : (grantRole(me, type: "list_folder", id: id) ?? "none")
        return ("list_folder", role, folder.owner, "private")
    }

    private func ownedCount(_ me: String) -> Int { lists.lists.values.filter { $0.owner == me && !$0.deleted }.count }

    private func fieldIndex(_ listID: String, _ key: String) -> Int? {
        lists.lists[listID]?.fields.firstIndex { $0["key"]?.stringValue == key }
    }

    /// nil: If-Match missing; .some(nil): OK; .some(reply): stale schema version.
    private func schemaCheck(_ call: MockCall, _ listID: String) -> MockReply?? {
        guard let header = call.headers["if-match"] else { return nil }
        let sent = Int(header.filter(\.isNumber)) ?? -1
        guard sent == lists.lists[listID]?.schemaVersion else {
            return .some(.error(409, "version_conflict", "The fields changed since you loaded them."))
        }
        return .some(nil)
    }

    static func matches(_ group: JSONValue, _ data: [String: JSONValue]) -> Bool {
        if let all = group["all"]?.arrayValue { return all.allSatisfy { matches($0, data) } }
        if let any = group["any"]?.arrayValue { return any.contains { matches($0, data) } }
        guard let key = group["field"]?.stringValue, let op = group["op"]?.stringValue else { return true }
        let value = data[key]
        let text = value?.stringValue?.lowercased() ?? value.map { $0.jsonString() } ?? ""
        let target = group["value"]?.stringValue?.lowercased() ?? group["value"]?.jsonString() ?? ""
        switch op {
        case "eq": return text == target
        case "neq": return text != target
        case "contains": return text.contains(target)
        case "not_contains": return !text.contains(target)
        case "empty": return value == nil || value == .null || text.isEmpty
        case "not_empty": return !(value == nil || value == .null || text.isEmpty)
        case "gt", "gte", "lt", "lte":
            guard case .number(let n) = value ?? .null, case .number(let t) = group["value"] ?? .null else { return false }
            return op == "gt" ? n > t : op == "gte" ? n >= t : op == "lt" ? n < t : n <= t
        default: return true
        }
    }

    static func sortKey(_ value: JSONValue?) -> String {
        switch value {
        case .number(let n): String(format: "%020.6f", n + 1e12)
        case .string(let s): s.lowercased()
        case .bool(let b): b ? "1" : "0"
        default: ""
        }
    }

    private func listJSON(_ list: MockListStore.List, me: String, expanded: Bool = false, expand: Set<String> = ["fields", "my_role"]) -> JSONValue {
        var json: [String: JSONValue] = [
            "id": .string(list.id), "title": .string(list.title), "description": .optional(list.description),
            "folder_id": .optional(list.folderID), "parent_list_id": .optional(list.parentID), "visibility": .string(list.visibility),
            "row_count": .number(Double(lists.rows.values.filter { $0.listID == list.id && !$0.deleted }.count)),
            "schema_version": .number(Double(list.schemaVersion)), "source": .string(list.source), "slug": nil,
            "route": .string("/lists/\(list.id)"), "owner_id": .string(list.owner), "org_id": nil, "collaborative": false,
            "searchable_rows": false, "created_at": state.iso(list.createdAt), "updated_at": state.iso(list.createdAt),
        ]
        if list.deleted { json["deleted_at"] = state.iso(list.createdAt) }
        json["my_role"] = .string(listRole(list, me))
        if expanded {
            if expand.contains("fields") { json["fields"] = .array(list.fields.filter { $0["archived_at"]?.isNull ?? true }) }
            if expand.contains("views") {
                json["views"] = .array(lists.views.values.filter { $0.listID == list.id && ($0.scope == "shared" || $0.owner == me) }
                    .sorted { $0.id < $1.id }.map(viewJSON))
            }
            if expand.contains("watching") { json["watching"] = .bool(docs.watches["\(me)>\(list.id)"] != nil) }
            if expand.contains("owner") {
                let owner = state.users[list.owner]
                json["owner"] = ["id": .string(list.owner), "handle": .optional(owner?.handle), "display_name": .optional(owner?.displayName), "avatar_url": nil]
            }
            if expand.contains("breadcrumbs") {
                var crumbs: [JSONValue] = []
                var parent = list.parentID
                while let id = parent, let ancestor = lists.lists[id], crumbs.count < 16 {
                    if listRole(ancestor, me) != "none" { crumbs.insert(["id": .string(id), "title": .string(ancestor.title)], at: 0) }
                    parent = ancestor.parentID
                }
                json["breadcrumbs"] = .array(crumbs)
            }
        }
        return .object(json)
    }

    private func rowJSON(_ row: MockListStore.Row) -> JSONValue {
        ["id": .string(row.id), "list_id": .string(row.listID), "data": .object(row.data), "version": .number(Double(row.version)),
         "position": .string(String(format: "%012.4f", row.position)), "created_at": state.iso(row.updatedAt), "updated_at": state.iso(row.updatedAt),
         "created_by": nil, "updated_by": nil, "external_ref": nil]
    }

    private func viewJSON(_ view: MockListStore.View) -> JSONValue {
        ["id": .string(view.id), "list_id": .string(view.listID), "name": .string(view.name), "kind": .string(view.kind),
         "scope": .string(view.scope), "owner_id": .optional(view.owner), "is_default": .bool(view.isDefault), "config": view.config,
         "forked_from": nil, "position": 0]
    }

    private func folderJSON(_ id: String) -> JSONValue {
        let folder = lists.folders[id]
        let count = lists.lists.values.filter { $0.folderID == id && !$0.deleted }.count
        return ["id": .string(id), "name": .string(folder?.name ?? ""), "parent_id": .optional(folder?.parent), "owner_id": .string(folder?.owner ?? ""),
                "position": nil, "created_at": nil, "updated_at": nil, "list_count": .number(Double(count))]
    }

    private func connectionJSON(_ id: String) -> JSONValue {
        let connection = lists.connections[id]
        return ["id": .string(id), "from_list_id": .string(connection?.from ?? ""), "to_list_id": .string(connection?.to ?? ""), "label": .optional(connection?.label)]
    }

    private func templateJSON(_ id: String) -> JSONValue {
        let template = lists.templates[id]
        return ["id": .string(id), "name": .string(template?.name ?? ""), "description": nil, "scope": "personal", "owner_id": .optional(template?.owner),
                "fields": .array(template?.fields ?? []), "sample_rows": .array(template?.rows ?? []), "created_at": nil]
    }

    private func commentJSON(_ comment: (id: String, author: String, body: String, at: Date)) -> JSONValue {
        let user = state.users[comment.author]
        return ["id": .string(comment.id), "body": .string(comment.body), "created_at": state.iso(comment.at), "edited_at": nil, "parent_id": nil,
                "author": ["id": .string(comment.author), "handle": .string(user?.handle ?? ""), "display_name": .string(user?.displayName ?? ""), "avatar_url": nil, "inactive": false]]
    }
}
