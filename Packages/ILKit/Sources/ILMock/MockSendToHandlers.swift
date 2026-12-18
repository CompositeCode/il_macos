import Foundation
import ILCore

/// Undo records for Send to… commits.
final class MockSendToStore: @unchecked Sendable {
    struct Op { var listID: String?; var documentID: String?; var drafts: [String]; var rows: [String]; var appendedDoc: (id: String, before: String)? }
    var ops: [String: Op] = [:]
}

extension MockInterlinedList {
    /// `POST /v1/materialize/preview`, `POST /v1/materialize`, `DELETE /v1/materialize/{op_id}`. Runs under `state.lock`.
    func handleSendTo(_ call: MockCall, me: String) -> MockReply? {
        switch call.operationID {
        case "postMaterializePreview":
            guard let proposal = sendProposal(call, me: me) else { return .error(422, "validation_failed", "Nothing to send.") }
            return .ok(proposal)
        case "postMaterialize":
            return commitSend(call, me: me)
        case "deleteMaterializeOpId":
            guard let id = call.segment(after: "materialize"), let op = sendTo.ops.removeValue(forKey: id) else { return .notFound }
            var deleted: [String: JSONValue] = [:]
            if let list = op.listID { lists.lists[list]?.deleted = true; deleted["list_id"] = .string(list) }
            if let doc = op.documentID { docs.docs[doc]?.deleted = true; deleted["document_id"] = .string(doc) }
            if !op.drafts.isEmpty {
                state.messages.removeAll { op.drafts.contains($0.id) }
                deleted["draft_message_ids"] = .array(op.drafts.map(JSONValue.string))
            }
            for row in op.rows { lists.rows[row]?.deleted = true }
            var reply: [String: JSONValue] = ["op_id": .string(id), "status": "undone", "deleted": .object(deleted)]
            if !op.rows.isEmpty { reply["removed_row_ids"] = .array(op.rows.map(JSONValue.string)) }
            if let appended = op.appendedDoc {
                docs.docs[appended.id]?.markdown = appended.before
                reply["document"] = ["id": .string(appended.id), "result": "removed"]
            }
            return .ok(.object(reply))
        default:
            return nil
        }
    }

    /// Items gathered from the source: (title, rows as field → value, markdown lines, source refs).
    private func gather(_ source: JSONValue, me: String) -> (title: String, rows: [[String: JSONValue]], lines: [String], refs: [JSONValue])? {
        let ids = source["ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
        switch source["type"]?.stringValue {
        case "messages", "thread":
            var messages = ids.compactMap { state.message($0) }
            if source["type"]?.stringValue == "thread", let root = messages.first {
                messages = [root] + state.messages.filter { $0.parentID == root.id }
            }
            guard !messages.isEmpty else { return nil }
            let rows: [[String: JSONValue]] = messages.map {
                ["content": .string($0.content), "author": .string(state.users[$0.authorID]?.handle ?? ""),
                 "published": state.iso($0.publishedAt), "link": .string("https://interlinedlist.com/@\(state.users[$0.authorID]?.handle ?? "")/m/\($0.id)")]
            }
            return ("Messages", rows, messages.map { "> \($0.content)\n> — @\(state.users[$0.authorID]?.handle ?? "")" },
                    messages.map { ["type": "message", "id": .string($0.id)] })
        case "tag":
            let tag = (source["tag"]?.stringValue ?? "").lowercased()
            let messages = state.messages.filter { $0.tags.map { $0.lowercased() }.contains(tag) && $0.visibility == "public" }
            return ("#\(tag)", messages.map { ["content": .string($0.content)] }, messages.map { "> \($0.content)" },
                    messages.map { ["type": "message", "id": .string($0.id)] })
        case "list", "rows":
            let listID = source["list_id"]?.stringValue ?? ids.first ?? ""
            guard let list = lists.lists[listID] else { return nil }
            let wanted = source["type"]?.stringValue == "rows" ? Set(ids) : nil
            let rows = lists.rows.values.filter { $0.listID == listID && !$0.deleted && (wanted == nil || wanted!.contains($0.id)) }
                .sorted { $0.position < $1.position }
            return (list.title, rows.map(\.data), rows.map { "- " + $0.data.values.compactMap(\.stringValue).joined(separator: " · ") },
                    [["type": "list", "id": .string(listID)]])
        case "document", "selection":
            let text: String
            var refs: [JSONValue] = []
            var title = "Selection"
            if let id = ids.first, let doc = docs.docs[id] {
                text = doc.markdown
                title = doc.title
                refs = [["type": "document", "id": .string(id)]]
            } else {
                text = source["selection"]?["text"]?.stringValue ?? ""
            }
            let items = text.components(separatedBy: "\n").compactMap { line -> (String, Bool)? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let m = trimmed.firstMatch(of: /^[-*]\s+\[( |x)\]\s+(.*)$/) { return (String(m.2), m.1 == "x") }
                if let m = trimmed.firstMatch(of: /^(?:[-*+]|\d+[.)])\s+(.*)$/) { return (String(m.1), false) }
                return nil
            }
            return (title, items.map { ["title": .string($0.0), "done": .bool($0.1)] }, text.components(separatedBy: "\n"), refs)
        default:
            return nil
        }
    }

    private func sendProposal(_ call: MockCall, me: String) -> JSONValue? {
        guard let source = call.body?["source"], let gathered = gather(source, me: me) else { return nil }
        let target = call.string("target") ?? "list"
        let into = call.body?["into"]
        var keys = Array(Set(gathered.rows.flatMap(\.keys))).sorted()
        if keys.isEmpty { keys = ["title"] }
        let fields: [JSONValue] = keys.enumerated().map { offset, key in
            ["key": .string(key), "label": .string(key.capitalized), "type": key == "done" ? "boolean" : "text",
             "required": false, "hidden": false, "display_order": .number(Double(offset))]
        }
        var proposal: [String: JSONValue] = [
            "target": .string(target), "title": .string(gathered.title), "sources": .array(gathered.refs), "truncated": false, "tags": [],
        ]
        let embed = call.string("insert_as") == "embed"
        switch target {
        case "list", "list_and_document":
            if into?["type"]?.stringValue == "list", let listID = into?["id"]?.stringValue, let list = lists.lists[listID] {
                let targetKeys = list.fields.compactMap { $0["key"]?.stringValue }
                var mapping = (call.body?["options"]?["mapping"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
                for key in keys where mapping[key] == nil && targetKeys.contains(key) { mapping[key] = key }
                if mapping.isEmpty, let first = keys.first, let firstTarget = targetKeys.first { mapping[first] = firstTarget }
                proposal["fields"] = .array(list.fields)
                proposal["source_fields"] = .array(fields)
                proposal["mapping"] = .object(mapping.mapValues(JSONValue.string))
                proposal["rows"] = .array(gathered.rows.map { row in
                    .object(Dictionary(uniqueKeysWithValues: mapping.compactMap { source, dest in row[source].map { (dest, $0) } }))
                })
                proposal["into"] = ["type": "list", "id": .string(listID), "title": .string(list.title)]
            } else {
                proposal["fields"] = .array(fields)
                proposal["rows"] = .array(gathered.rows.map { .object($0) })
            }
            if target == "list_and_document" { proposal["markdown"] = .string(gathered.lines.joined(separator: "\n\n")) }
        case "document":
            let markdown = embed
                ? gathered.refs.map { "[\($0["type"]?.stringValue ?? "item")](https://interlinedlist.com/\($0["type"]?.stringValue == "list" ? "lists" : "docs")/\($0["id"]?.stringValue ?? "") \"il-embed\")" }.joined(separator: "\n")
                : gathered.lines.joined(separator: "\n\n")
            proposal["markdown"] = .string(markdown)
            if into?["type"]?.stringValue == "document", let id = into?["id"]?.stringValue, let doc = docs.docs[id] {
                let headings = doc.markdown.components(separatedBy: "\n").filter { $0.hasPrefix("#") }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }
                proposal["into"] = ["type": "document", "id": .string(id), "title": .string(doc.title), "headings": .array(headings.map(JSONValue.string))]
            }
        default:
            let text = gathered.lines.prefix(5).joined(separator: "\n")
            proposal["message"] = .string(text)
            if call.body?["options"]?["thread"]?.boolValue == true { proposal["parts"] = .array(gathered.lines.prefix(5).map(JSONValue.string)) }
        }
        return .object(proposal)
    }

    private func commitSend(_ call: MockCall, me: String) -> MockReply {
        guard let source = call.body?["source"], let gathered = gather(source, me: me) else { return .error(422, "validation_failed", "Nothing to send.") }
        let target = call.string("target") ?? "list"
        let preview = call.body?["preview"]
        let into = call.body?["into"]
        let opID = state.ids.next("op")
        var op = MockSendToStore.Op(listID: nil, documentID: nil, drafts: [], rows: [], appendedDoc: nil)
        var result: [String: JSONValue] = ["op_id": .string(opID), "undo_until": state.iso(Date().addingTimeInterval(600)),
                                           "references": [], "tags": preview?["tags"] ?? [], "sources": .array(gathered.refs), "truncated": false]
        let title = preview?["title"]?.stringValue ?? gathered.title
        let rows = (preview?["rows"]?.arrayValue ?? gathered.rows.map { .object($0) }).map { $0.objectValue ?? [:] }
        if target == "list" || target == "list_and_document" {
            if into?["type"]?.stringValue == "list", let listID = into?["id"]?.stringValue {
                let ids = rows.prefix(500).map { addRow(listID, $0) }
                op.rows = ids
                result["appended"] = ["type": "list", "id": .string(listID), "row_ids": .array(ids.map(JSONValue.string)), "count": .number(Double(ids.count))]
            } else {
                if lists.lists.values.filter({ $0.owner == me && !$0.deleted }).count >= 1, state.users[me]?.plan != "standard" {
                    return .error(403, "plan_required", "The Free plan includes 1 list.")
                }
                let fields = preview?["fields"]?.arrayValue ?? []
                let id = addList(owner: me, title: title, fields: fields)
                for row in rows { addRow(id, row) }
                op.listID = id
                result["list_id"] = .string(id)
            }
        }
        if target == "document" || target == "list_and_document" {
            let markdown = preview?["markdown"]?.stringValue ?? gathered.lines.joined(separator: "\n\n")
            if into?["type"]?.stringValue == "document", let id = into?["id"]?.stringValue, let doc = docs.docs[id] {
                op.appendedDoc = (id, doc.markdown)
                docs.docs[id]?.markdown = doc.markdown + "\n\n" + markdown
                docs.docs[id]?.version += 1
                result["appended"] = ["type": "document", "id": .string(id), "position": ["kind": "end"], "version": .number(Double(doc.version + 1))]
            } else {
                let id = addDocument(owner: me, title: title, folder: nil, markdown: markdown)
                op.documentID = id
                result["document_id"] = .string(id)
            }
        }
        if target == "message" {
            let parts = preview?["parts"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let texts = parts.isEmpty ? [preview?["message"]?.stringValue ?? gathered.lines.first ?? ""] : parts
            op.drafts = texts.map { text in
                let id = state.post(by: me, text)
                if let index = state.index(of: id) { state.messages[index].status = "draft"; state.messages[index].publishedAt = nil }
                return id
            }
            if op.drafts.count == 1 { result["draft_message_id"] = .string(op.drafts[0]) } else { result["draft_message_ids"] = .array(op.drafts.map(JSONValue.string)) }
        }
        sendTo.ops[opID] = op
        return .created(.object(result))
    }
}
