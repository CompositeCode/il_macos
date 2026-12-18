#if IL_YRS
import Foundation
import ILCore
import ILDocModel

/// The mock server's collaborative document state: one yrs document per InterlinedList document,
/// seeded from its Markdown the first time `/state` or `/updates` touches it, and a watermark
/// counter shared across documents (as on the server, a jump alone is not a gap).
final class MockYjsStore: @unchecked Sendable {
    static let maxUpdateBytes = 256 * 1024
    static var schemaVersion: String { DocSchema.version }

    var documents: [String: YrsDocument] = [:]
    var watermarks: [String: Int] = [:]
    var nextWatermark = 100
    /// Overrides `schema_version` for a document (tests of the read-only fallback).
    var schemaVersions: [String: String] = [:]
    /// Every body posted to `/updates`, in order (tests check batching and size).
    var received: [(document: String, body: Data)] = []
}

extension MockInterlinedList {

    /// Call under `state.lock`.
    func yjsDocument(_ id: String) -> YrsDocument {
        if let existing = yjs.documents[id] { return existing }
        // The server's own client id for converted content.
        let document = YrsDocument(clientID: 7)
        _ = try? document.replaceContent(with: MockMarkdownImport.document(docs.docs[id]?.markdown ?? ""))
        yjs.documents[id] = document
        return document
    }

    func yjsEncodedState(_ id: String) -> Data? { try? yjsDocument(id).encodeStateAsUpdate() }

    /// Applies a posted update; `false` if it isn't a Yjs update. Keeps `markdown` live.
    func yjsApply(_ id: String, _ update: Data) -> Bool {
        let document = yjsDocument(id)
        guard (try? document.apply(update: update)) != nil else { return false }
        if let tree = try? document.prosemirrorJSON() { docs.docs[id]?.markdown = MarkdownSerializer.markdown(tree) }
        docs.docs[id]?.updatedAt = state.tick()
        return true
    }

    /// Stores an update: returns its watermark and the document's previous one.
    func yjsStored(_ id: String) -> (watermark: Int, previous: Int) {
        let previous = yjs.watermarks[id] ?? 0
        let watermark = yjs.nextWatermark
        yjs.nextWatermark += 1
        yjs.watermarks[id] = watermark
        return (watermark, previous)
    }

    /// A Markdown write (`PUT /content`, version restore) converted into the live Yjs document,
    /// writing only the difference.
    /// Returns the update and its watermarks, so open editors receive it as `doc.update`.
    @discardableResult
    func yjsImportMarkdown(_ id: String, _ markdown: String) -> (update: Data, watermark: Int, previous: Int)? {
        guard let document = yjs.documents[id] else { return nil } // seeded from Markdown on first use
        let tree = MockMarkdownImport.document(markdown)
        guard let update = try? document.replaceChildren(of: [], range: 0..<(document.childCount(at: [])), with: tree.children) else { return nil }
        let (watermark, previous) = yjsStored(id)
        return (update, watermark, previous)
    }

    // MARK: Test hooks

    /// The server's current Yjs state for a document.
    public func yjsState(documentID: String) -> Data? {
        state.lock.withLock { documentStore.docs[documentID] == nil ? nil : yjsEncodedState(documentID) }
    }

    /// Every update body posted for a document, in order.
    public func postedYjsUpdates(documentID: String) -> [Data] {
        state.lock.withLock { yjs.received.filter { $0.document == documentID }.map(\.body) }
    }

    /// Someone else's editor posts `update` (for example the website). With `deliver: false` the
    /// realtime event is lost, so the next one shows a gap and the client must reload `/state`.
    @discardableResult
    public func simulateYjsUpdate(documentID: String, byHandle handle: String, update: Data, deliver: Bool = true) -> Bool {
        let event: (Int, Int, String)? = state.lock.withLock {
            guard let user = state.user(handleOrID: handle), documentStore.docs[documentID] != nil,
                  yjsApply(documentID, update) else { return nil }
            let (watermark, previous) = yjsStored(documentID)
            return (watermark, previous, user.id)
        }
        guard let (watermark, previous, actor) = event else { return false }
        if deliver {
            realtime.emit(channel: "doc/\(documentID)", type: "doc.update", data: [
                "update": .string(update.base64EncodedString()), "watermark": .string("\(watermark)"),
                "prev_watermark": .string("\(previous)"), "actor": .string(actor),
            ])
        }
        return true
    }

    /// Makes the server report another `schema_version` for a document.
    public func setSchemaVersion(_ version: String, documentID: String) {
        state.lock.withLock { yjs.schemaVersions[documentID] = version }
    }

    /// Delivers a raw realtime event (awareness from a collaborator, for example).
    public func emitDocumentEvent(channel: String, type: String, data: ILCore.JSONValue) {
        realtime.emit(channel: channel, type: type, data: data)
    }
}

/// Just enough Markdown → ProseMirror for the mock's seeded documents (the real server has its own
/// converter): headings, paragraphs, bullet, ordered and task lists, quotes, code, rules, embeds,
/// and `**bold**` / `_italic_`.
enum MockMarkdownImport {
    static func document(_ markdown: String) -> PMNode {
        var blocks: [PMNode] = []
        var lines = markdown.components(separatedBy: "\n")[...]
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(PMNode(.paragraph, inline(paragraph.joined(separator: " ")))) }
            paragraph = []
        }
        while let line = lines.popFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flush(); continue }
            if trimmed.hasPrefix("```") {
                flush()
                var code: [String] = []
                while let next = lines.popFirst(), !next.hasPrefix("```") { code.append(next) }
                let language = String(trimmed.dropFirst(3))
                blocks.append(PMNode(.codeBlock, attrs: language.isEmpty ? nil : ["language": .string(language)],
                                     code.isEmpty ? [] : [.text(code.joined(separator: "\n"))]))
                continue
            }
            if let level = heading(trimmed) {
                flush()
                blocks.append(PMNode(.heading, attrs: ["level": .number(Double(level))], inline(String(trimmed.dropFirst(level + 1)))))
                continue
            }
            if trimmed == "---" || trimmed == "***" { flush(); blocks.append(PMNode(.horizontalRule)); continue }
            if let embed = embed(trimmed) { flush(); blocks.append(embed); continue }
            if trimmed.hasPrefix("> ") {
                flush()
                blocks.append(PMNode(.blockquote, [PMNode(.paragraph, inline(String(trimmed.dropFirst(2))))]))
                continue
            }
            if let (checked, text) = task(trimmed) {
                flush()
                let item = PMNode(.taskItem, attrs: ["checked": .bool(checked)], [PMNode(.paragraph, inline(text))])
                append(item, list: .taskList, to: &blocks)
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flush()
                append(PMNode(.listItem, [PMNode(.paragraph, inline(String(trimmed.dropFirst(2))))]), list: .bulletList, to: &blocks)
                continue
            }
            if let dot = trimmed.firstIndex(of: "."), trimmed[..<dot].allSatisfy(\.isNumber), !trimmed[..<dot].isEmpty,
               trimmed[trimmed.index(after: dot)...].hasPrefix(" ") {
                flush()
                let text = String(trimmed[trimmed.index(dot, offsetBy: 2)...])
                append(PMNode(.listItem, [PMNode(.paragraph, inline(text))]), list: .orderedList, to: &blocks)
                continue
            }
            paragraph.append(trimmed)
        }
        flush()
        if blocks.isEmpty { blocks = [PMNode(.paragraph)] }
        return PMNode(.doc, blocks).normalized()
    }

    private static func append(_ item: PMNode, list: DocSchema.Node, to blocks: inout [PMNode]) {
        if let last = blocks.last, last.type == list.rawValue {
            blocks[blocks.count - 1].content = last.children + [item]
        } else {
            blocks.append(PMNode(list, attrs: list == .orderedList ? ["start": 1] : nil, [item]))
        }
    }

    private static func heading(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).hasPrefix(" ") else { return nil }
        return hashes
    }

    private static func task(_ line: String) -> (Bool, String)? {
        for (prefix, checked) in [("- [ ] ", false), ("- [x] ", true), ("- [X] ", true)] where line.hasPrefix(prefix) {
            return (checked, String(line.dropFirst(prefix.count)))
        }
        return nil
    }

    private static func embed(_ line: String) -> PMNode? {
        guard line.hasPrefix("["), line.hasSuffix("\"il-embed\")"),
              let close = line.range(of: "]("), let space = line.range(of: " \"il-embed\")") else { return nil }
        let label = String(line[line.index(after: line.startIndex)..<close.lowerBound])
        let url = String(line[close.upperBound..<space.lowerBound])
        return PMNode(.ilEmbed, attrs: ["url": .string(url), "label": .string(label)])
    }

    /// `**bold**` and `_italic_`; everything else stays literal.
    static func inline(_ text: String) -> [PMNode] {
        var out: [PMNode] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            if rest.hasPrefix("**"), let end = rest.dropFirst(2).range(of: "**") {
                out.append(.text(String(rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound]), marks: [PMMark(.bold)]))
                rest = rest[end.upperBound...]
                continue
            }
            if rest.hasPrefix("_"), let end = rest.dropFirst().firstIndex(of: "_") {
                out.append(.text(String(rest[rest.index(after: rest.startIndex)..<end]), marks: [PMMark(.italic)]))
                rest = rest[rest.index(after: end)...]
                continue
            }
            let next = rest.dropFirst().firstIndex { $0 == "*" || $0 == "_" } ?? rest.endIndex
            out.append(.text(String(rest[..<next])))
            rest = rest[next...]
        }
        return out.filter { !($0.text ?? "").isEmpty }
    }
}
#endif
