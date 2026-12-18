import Foundation
import ILDocModel

/// Pasted HTML → ProseMirror blocks, following the parse rules of the website's schema (Tiptap):
/// headings, paragraphs, lists (including Tiptap and GitHub task lists), quotes, code blocks,
/// rules, tables, images, hard breaks, links and the six marks (also from inline CSS, which is how
/// Google Docs and Word mark bold and italic). Anything else contributes its content.
public enum HTMLImporter {

    public static func blocks(fromHTML html: String) -> [PMNode] {
        var source = html
        if !source.localizedCaseInsensitiveContains("<html") {
            source = "<html><head><meta charset=\"utf-8\"></head><body>\(html)</body></html>"
        }
        guard let data = source.data(using: .utf8),
              let xml = try? XMLDocument(data: data, options: [.documentTidyHTML]),
              let root = xml.rootElement() else { return [] }
        let body = root.elements(forName: "body").first ?? root
        var builder = Builder()
        builder.walkChildren(of: body, marks: [])
        builder.flush()
        var doc = PMNode(type: "doc", content: builder.blocks)
        Normalizer.normalize(&doc)
        return doc.children.isEmpty ? [] : doc.normalized().children
    }

    /// Accumulates blocks, with an open paragraph for loose inline content.
    struct Builder {
        var blocks: [PMNode] = []
        var inline: [PMNode] = []

        mutating func flush() {
            let content = trimmed(inline)
            inline = []
            guard !content.isEmpty else { return }
            blocks.append(PMNode(type: "paragraph", content: content))
        }

        /// Collapses whitespace at the edges of a block, as a browser does.
        private func trimmed(_ nodes: [PMNode]) -> [PMNode] {
            var nodes = PMNode(type: "x", content: nodes).normalized().children
            if let first = nodes.first, first.isText {
                let text = String((first.text ?? "").drop { $0 == " " })
                if text.isEmpty { nodes.removeFirst() } else { nodes[0].text = text }
            }
            if let last = nodes.last, last.isText {
                var text = last.text ?? ""
                while text.hasSuffix(" ") { text.removeLast() }
                if text.isEmpty { nodes.removeLast() } else { nodes[nodes.count - 1].text = text }
            }
            return nodes
        }

        mutating func walkChildren(of element: XMLNode, marks: [PMMark]) {
            for child in element.children ?? [] { walk(child, marks: marks) }
        }

        mutating func walk(_ node: XMLNode, marks: [PMMark]) {
            if node.kind == .text {
                let collapsed = (node.stringValue ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                guard !collapsed.isEmpty else { return }
                if collapsed == " ", inline.isEmpty { return }
                inline.append(.text(collapsed, marks: marks))
                return
            }
            guard let element = node as? XMLElement, let name = element.name?.lowercased() else { return }
            switch name {
            case "script", "style", "head", "meta", "title", "noscript", "template":
                return
            case "p":
                flush()
                walkChildren(of: element, marks: marks)
                flush()
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                let content = HTMLImporter.inlineContent(of: element, marks: marks)
                blocks.append(PMNode(type: "heading", attrs: ["level": .number(Double(Int(String(name.last!)) ?? 1))], content: content))
            case "ul", "ol":
                flush()
                if let list = HTMLImporter.list(element, marks: marks) { blocks.append(list) }
            case "li":
                // A stray item outside a list: its content.
                flush()
                walkChildren(of: element, marks: marks)
                flush()
            case "blockquote":
                flush()
                var inner = Builder()
                inner.walkChildren(of: element, marks: marks)
                inner.flush()
                blocks.append(PMNode(type: "blockquote", content: inner.blocks.isEmpty ? [PMNode(type: "paragraph")] : inner.blocks))
            case "pre":
                flush()
                let text = (element.stringValue ?? "").replacingOccurrences(of: "\r\n", with: "\n")
                let code = element.elements(forName: "code").first
                let language = (code?.attribute(forName: "class")?.stringValue ?? "")
                    .split(separator: " ").first { $0.hasPrefix("language-") }.map { String($0.dropFirst(9)) }
                var body = text
                if body.hasSuffix("\n") { body.removeLast() }
                blocks.append(PMNode(type: "codeBlock", attrs: language.map { ["language": .string($0)] },
                                     content: body.isEmpty ? [] : [.text(body)]))
            case "hr":
                flush()
                blocks.append(PMNode(.horizontalRule))
            case "table":
                flush()
                if let table = HTMLImporter.table(element, marks: marks) { blocks.append(table) }
            case "br":
                inline.append(PMNode(.hardBreak))
            case "img":
                guard let src = element.attribute(forName: "src")?.stringValue, !src.isEmpty, !src.hasPrefix("data:") else { return }
                var attrs: [String: JSONValue] = ["src": .string(src)]
                if let alt = element.attribute(forName: "alt")?.stringValue, !alt.isEmpty { attrs["alt"] = .string(alt) }
                if let title = element.attribute(forName: "title")?.stringValue, !title.isEmpty { attrs["title"] = .string(title) }
                inline.append(PMNode(type: "image", attrs: attrs))
            case "div" where element.attribute(forName: "data-type")?.stringValue == "il-embed":
                flush()
                let url = element.attribute(forName: "data-url")?.stringValue ?? ""
                guard !url.isEmpty else { return }
                var attrs: [String: JSONValue] = ["url": .string(url)]
                if let label = element.attribute(forName: "data-label")?.stringValue, !label.isEmpty { attrs["label"] = .string(label) }
                blocks.append(PMNode(type: "ilEmbed", attrs: attrs))
            case "div", "section", "article", "header", "footer", "main", "aside", "nav", "figure", "figcaption",
                 "dl", "dt", "dd", "address", "details", "summary", "center":
                // Block containers: their content, as separate blocks.
                flush()
                walkChildren(of: element, marks: marks)
                flush()
            default:
                walkChildren(of: element, marks: HTMLImporter.marks(for: element, name: name, inside: marks))
            }
        }
    }

    // MARK: Marks

    static func marks(for element: XMLElement, name: String, inside marks: [PMMark]) -> [PMMark] {
        var out = marks
        func add(_ type: String, _ attrs: [String: JSONValue]? = nil) {
            if out.contains(where: { $0.type == "code" }) { return }
            out.removeAll { $0.type == type }
            if type == "code" { out = [] }
            out.append(PMMark(type: type, attrs: attrs))
        }
        func remove(_ type: String) { out.removeAll { $0.type == type } }
        switch name {
        case "strong": add("bold")
        case "b":
            // Google Docs wraps everything in <b style="font-weight:normal">.
            if !(style(element)["font-weight"].map { $0 == "normal" || $0 == "400" } ?? false) { add("bold") }
        case "em", "i", "cite", "var": add("italic")
        case "u", "ins": add("underline")
        case "s", "del", "strike": add("strike")
        case "code", "kbd", "samp", "tt": add("code")
        case "a":
            if let href = element.attribute(forName: "href")?.stringValue, !href.isEmpty, !href.lowercased().hasPrefix("javascript:") {
                add("link", EditorCommands.linkMark(href: href).attrs)
            }
        default: break
        }
        let css = style(element)
        if let weight = css["font-weight"] {
            if weight == "bold" || weight == "bolder" || (Int(weight) ?? 0) >= 600 { add("bold") }
            else if weight == "normal" || (Int(weight) ?? 1000) < 600 { remove("bold") }
        }
        if css["font-style"] == "italic" { add("italic") }
        if let decoration = css["text-decoration"] ?? css["text-decoration-line"] {
            if decoration.contains("underline") { add("underline") }
            if decoration.contains("line-through") { add("strike") }
        }
        return out
    }

    static func style(_ element: XMLElement) -> [String: String] {
        guard let style = element.attribute(forName: "style")?.stringValue else { return [:] }
        var out: [String: String] = [:]
        for declaration in style.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if parts.count == 2 { out[parts[0]] = parts[1] }
        }
        return out
    }

    // MARK: Structures

    /// Inline content of an element that must be one textblock (headings).
    static func inlineContent(of element: XMLElement, marks: [PMMark]) -> [PMNode] {
        var inner = Builder()
        inner.walkChildren(of: element, marks: marks)
        inner.flush()
        return inner.blocks.flatMap { $0.isTextblock ? $0.children : [] }
    }

    static func list(_ element: XMLElement, marks: [PMMark]) -> PMNode? {
        let items = (element.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.name?.lowercased() == "li" }
        guard !items.isEmpty else { return nil }
        let ordered = element.name?.lowercased() == "ol"
        let isTiptapTasks = element.attribute(forName: "data-type")?.stringValue == "taskList"
        let checkboxes = items.map(checkbox(in:))
        let isTasks = !ordered && (isTiptapTasks || checkboxes.allSatisfy { $0 != nil })
        let nodes = items.enumerated().map { i, item -> PMNode in
            var inner = Builder()
            inner.walkChildren(of: item, marks: marks)
            inner.flush()
            let content = inner.blocks.isEmpty ? [PMNode(type: "paragraph")] : inner.blocks
            if isTasks {
                let checked = item.attribute(forName: "data-checked")?.stringValue == "true" || checkboxes[i] == true
                return PMNode(type: "taskItem", attrs: ["checked": .bool(checked)], content: content)
            }
            return PMNode(type: "listItem", content: content)
        }
        if isTasks { return PMNode(type: "taskList", content: nodes) }
        if ordered {
            let start = Int(element.attribute(forName: "start")?.stringValue ?? "") ?? 1
            return PMNode(type: "orderedList", attrs: ["start": .number(Double(start))], content: nodes)
        }
        return PMNode(type: "bulletList", content: nodes)
    }

    /// GitHub-style task items: `<li><input type="checkbox" checked> …`.
    private static func checkbox(in item: XMLElement) -> Bool? {
        func find(_ node: XMLNode) -> XMLElement? {
            if let element = node as? XMLElement, element.name?.lowercased() == "input",
               element.attribute(forName: "type")?.stringValue?.lowercased() == "checkbox" { return element }
            for child in node.children ?? [] where (child as? XMLElement)?.name?.lowercased() != "ul" {
                if let found = find(child) { return found }
            }
            return nil
        }
        guard let box = find(item) else { return nil }
        return box.attribute(forName: "checked") != nil
    }

    static func table(_ element: XMLElement, marks: [PMMark]) -> PMNode? {
        func rows(_ node: XMLNode) -> [XMLElement] {
            (node.children ?? []).compactMap { $0 as? XMLElement }.flatMap { child -> [XMLElement] in
                switch child.name?.lowercased() {
                case "tr": return [child]
                case "thead", "tbody", "tfoot": return rows(child)
                default: return []
                }
            }
        }
        let rowNodes = rows(element).map { row -> PMNode in
            let cells = (row.children ?? []).compactMap { $0 as? XMLElement }.filter { ["td", "th"].contains($0.name?.lowercased() ?? "") }
            return PMNode(type: "tableRow", content: cells.map { cell in
                var inner = Builder()
                inner.walkChildren(of: cell, marks: marks)
                inner.flush()
                let colspan = Int(cell.attribute(forName: "colspan")?.stringValue ?? "") ?? 1
                let rowspan = Int(cell.attribute(forName: "rowspan")?.stringValue ?? "") ?? 1
                return PMNode(type: cell.name?.lowercased() == "th" ? "tableHeader" : "tableCell",
                              attrs: ["colspan": .number(Double(colspan)), "rowspan": .number(Double(rowspan))],
                              content: inner.blocks.isEmpty ? [PMNode(type: "paragraph")] : inner.blocks)
            })
        }.filter { !$0.children.isEmpty }
        return rowNodes.isEmpty ? nil : PMNode(type: "table", content: rowNodes)
    }
}
