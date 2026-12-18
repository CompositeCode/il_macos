import Foundation
import ILAPI

/// What Send to… starts from (SPECIFICATION.md 12).
public enum SendSource: Hashable, Sendable {
    case messages([String])
    case thread(String)
    case tag(String, window: String = "week")
    case lists([String])
    case rows(listID: String, ids: [String])
    case document(String)
    case selection(String)

    var json: JSONValue {
        switch self {
        case .messages(let ids): ["type": "messages", "ids": .array(ids.map(JSONValue.string))]
        case .thread(let id): ["type": "thread", "ids": [.string(id)]]
        case .tag(let tag, let window): ["type": "tag", "tag": .string(tag), "window": .string(window)]
        case .lists(let ids): ["type": "list", "ids": .array(ids.map(JSONValue.string))]
        case .rows(let list, let ids): ["type": "rows", "list_id": .string(list), "ids": .array(ids.map(JSONValue.string))]
        case .document(let id): ["type": "document", "ids": [.string(id)]]
        case .selection(let text): ["type": "selection", "selection": ["text": .string(text)]]
        }
    }

    /// The `convert` AI input for this source.
    var aiSource: JSONValue { json }
}

/// Where it goes: something new, or into an existing list or document.
public enum SendDestination: Hashable, Sendable {
    case newList, newDocument, newListAndDocument, newMessage
    case intoList(id: String)
    case intoDocument(id: String, afterHeading: String?)

    public var target: String {
        switch self {
        case .newList, .intoList: "list"
        case .newDocument, .intoDocument: "document"
        case .newListAndDocument: "list_and_document"
        case .newMessage: "message"
        }
    }

    var into: JSONValue? {
        switch self {
        case .intoList(let id): ["type": "list", "id": .string(id)]
        case .intoDocument(let id, let heading):
            ["type": "document", "id": .string(id),
             "position": heading.map { ["kind": "after_heading", "heading": .string($0)] } ?? ["kind": "end"]]
        default: nil
        }
    }
}

public struct SendOptions: Hashable, Sendable {
    public var insertAsEmbed = false
    public var layout: String?        // table | sections | bullets (list → document)
    public var groupBy: String?       // none | day | author | tag (messages → document)
    public var asThread = false       // message target
    public var mapping: [String: String] = [:]  // appending to a list: source key → target field key
    public init() {}
}

/// The editable proposal (`MaterializePreview`).
public struct SendPreview: Sendable, Hashable {
    public var title: String
    public var fields: [FieldItem]
    public var sourceFields: [FieldItem]
    public var rows: [[String: JSONValue]]
    public var markdown: String
    public var message: String
    public var parts: [String]
    public var tags: [String]
    public var mapping: [String: String]
    public var headings: [String]
    public var truncated: Bool

    init(_ v: JSONValue) {
        title = v["title"]?.stringValue ?? ""
        fields = (v["fields"]?.arrayValue ?? []).map(FieldItem.init)
        sourceFields = (v["source_fields"]?.arrayValue ?? []).map(FieldItem.init)
        rows = (v["rows"]?.arrayValue ?? []).map { $0.objectValue ?? [:] }
        markdown = v["markdown"]?.stringValue ?? ""
        message = v["message"]?.stringValue ?? ""
        parts = v["parts"]?.arrayValue?.compactMap(\.stringValue) ?? []
        tags = v["tags"]?.arrayValue?.compactMap(\.stringValue) ?? []
        mapping = (v["mapping"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
        headings = v["into"]?["headings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        truncated = v["truncated"]?.boolValue ?? false
    }

    /// The user's edits, sent back as `preview` on commit.
    var edits: JSONValue {
        var object: [String: JSONValue] = ["title": .string(title), "tags": .array(tags.prefix(10).map(JSONValue.string))]
        if !fields.isEmpty { object["fields"] = .array(fields.map(\.raw)) }
        if !rows.isEmpty { object["rows"] = .array(rows.prefix(500).map { .object($0) }) }
        if !markdown.isEmpty { object["markdown"] = .string(markdown) }
        if !message.isEmpty { object["message"] = .string(message) }
        if !parts.isEmpty { object["parts"] = .array(parts.map(JSONValue.string)) }
        return .object(object)
    }

    /// Applies `ai.done` output from Enhance with AI (same shape as the edits).
    public mutating func apply(_ output: JSONValue) {
        let updated = SendPreview(output)
        if !updated.title.isEmpty { title = updated.title }
        if !updated.fields.isEmpty { fields = updated.fields }
        if !updated.rows.isEmpty { rows = updated.rows }
        if !updated.markdown.isEmpty { markdown = updated.markdown }
        if !updated.message.isEmpty { message = updated.message }
        if !updated.parts.isEmpty { parts = updated.parts }
    }
}

public struct SendResult: Sendable, Hashable {
    public var opID: String
    public var listID: String?
    public var documentID: String?
    public var draftMessageIDs: [String]
    public var appendedRowIDs: [String]
    public var appendedDocumentID: String?
    public var undoUntil: Date?
}

/// Send to… over `POST /v1/materialize/preview`, `POST /v1/materialize` and `DELETE /v1/materialize/{op_id}`.
public struct SendToService: Sendable {
    let client: Client
    public init(client: Client) { self.client = client }

    private func body(_ source: SendSource, _ destination: SendDestination, _ options: SendOptions) -> [String: JSONValue] {
        var body: [String: JSONValue] = ["source": source.json, "target": .string(destination.target)]
        if let into = destination.into { body["into"] = into }
        if options.insertAsEmbed { body["insert_as"] = "embed" }
        var opts: [String: JSONValue] = [:]
        if let layout = options.layout { opts["layout"] = .string(layout) }
        if let groupBy = options.groupBy { opts["group_by"] = .string(groupBy) }
        if options.asThread { opts["thread"] = true }
        if !options.mapping.isEmpty { opts["mapping"] = .object(options.mapping.mapValues(JSONValue.string)) }
        if !opts.isEmpty { body["options"] = .object(opts) }
        return body
    }

    public func preview(_ source: SendSource, to destination: SendDestination, options: SendOptions = SendOptions()) async throws -> SendPreview {
        try await api {
            let value = try json(try await client.postMaterializePreview(body: .json(try payload(.object(body(source, destination, options))))).ok.body.json)
            return SendPreview(value)
        }
    }

    public func commit(_ source: SendSource, to destination: SendDestination, options: SendOptions = SendOptions(),
                       preview: SendPreview, aiGenerationID: String? = nil) async throws -> SendResult {
        try await api {
            var request = body(source, destination, options)
            request["preview"] = preview.edits
            if let aiGenerationID { request["ai_generation_id"] = .string(aiGenerationID) }
            let value = try json(try await client.postMaterialize(body: .json(try payload(.object(request)))).created.body.json)
            return SendResult(
                opID: value["op_id"]?.stringValue ?? "", listID: value["list_id"]?.stringValue, documentID: value["document_id"]?.stringValue,
                draftMessageIDs: (value["draft_message_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []) + [value["draft_message_id"]?.stringValue].compactMap { $0 },
                appendedRowIDs: value["appended"]?["row_ids"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                appendedDocumentID: value["appended"]?["type"]?.stringValue == "document" ? value["appended"]?["id"]?.stringValue : nil,
                undoUntil: ISO8601.date(value["undo_until"]?.stringValue)
            )
        }
    }

    /// Undo within 10 minutes of the commit.
    public func undo(_ opID: String) async throws {
        try await api { _ = try await client.deleteMaterializeOpId(path: .init(opId: opID)).ok }
    }
}

public extension Session {
    var sendTo: SendToService { SendToService(client: client) }

    /// Enhance with AI (Standard): a `convert` preview for the same source and destination.
    func enhanceSend(_ source: SendSource, to destination: SendDestination) -> AsyncThrowingStream<AIUpdate, any Error> {
        let mode: String = switch destination {
        case .newList, .newListAndDocument: "to_list"
        case .intoList: "map_to_list"
        case .newMessage: "to_message"
        case .newDocument: "to_document"
        case .intoDocument: "merge_into_document"
        }
        var input: [String: JSONValue] = ["mode": .string(mode), "source": source.aiSource]
        if let into = destination.into { input["into"] = into }
        return ai.preview(feature: "convert", input: .object(input))
    }
}
