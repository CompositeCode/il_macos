import Foundation

/// GFM Markdown for preview, copy and export, following the website's conversion
/// (`doc-schema.json` → `markdown`): underline as `<u>…</u>`, `ilEmbed` as
/// `[label](url "il-embed")` on its own line, tables with a header row.
public enum MarkdownSerializer {

    public static func markdown(_ doc: PMNode) -> String {
        blocks(doc.children, indent: "").joined(separator: "\n\n") + "\n"
    }

    private static func blocks(_ nodes: [PMNode], indent: String) -> [String] {
        nodes.map { block($0, indent: indent) }
    }

    private static func block(_ node: PMNode, indent: String) -> String {
        switch node.nodeType {
        case .paragraph: return inline(node.children)
        case .heading:
            let level = Int(node.attrs?["level"]?.numberValue ?? 1)
            return String(repeating: "#", count: max(1, min(6, level))) + " " + inline(node.children)
        case .blockquote:
            return blocks(node.children, indent: "").joined(separator: "\n\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        case .bulletList:
            return node.children.map { listItem($0, marker: "- ") }.joined(separator: "\n")
        case .orderedList:
            let start = Int(node.attrs?["start"]?.numberValue ?? 1)
            return node.children.enumerated().map { listItem($1, marker: "\(start + $0). ") }.joined(separator: "\n")
        case .taskList:
            return node.children.map {
                listItem($0, marker: ($0.attrs?["checked"]?.boolValue ?? false) ? "- [x] " : "- [ ] ")
            }.joined(separator: "\n")
        case .codeBlock:
            let lang = node.attrs?["language"]?.stringValue ?? ""
            let body = node.textContent
            let fence = body.contains("```") ? "~~~~" : "```"
            return "\(fence)\(lang)\n\(body)\n\(fence)"
        case .horizontalRule: return "---"
        case .ilEmbed:
            let url = node.attrs?["url"]?.stringValue ?? ""
            let label = node.attrs?["label"]?.stringValue ?? url
            return "[\(escape(label))](\(url) \"il-embed\")"
        case .table: return table(node)
        default: return inline(node.children)
        }
    }

    /// Continuation lines align with the list marker's content column ("- " for task items:
    /// the checkbox is part of the item's content in GFM).
    private static func listItem(_ item: PMNode, marker: String) -> String {
        let pad = String(repeating: " ", count: marker.hasPrefix("- [") ? 2 : marker.count)
        let body = blocks(item.children, indent: "").joined(separator: "\n")
        return body.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .map { $0 == 0 ? marker + $1 : ($1.isEmpty ? "" : pad + $1) }
            .joined(separator: "\n")
    }

    private static func table(_ node: PMNode) -> String {
        let rows = node.children.map { row in
            row.children.map { cell in
                cell.children.map { inline($0.children) }.joined(separator: " ").replacingOccurrences(of: "|", with: "\\|")
            }
        }
        guard let header = rows.first else { return "" }
        let headerCells = node.children.first?.children ?? []
        let aligns = headerCells.map { cell -> String in
            switch cell.attrs?["align"]?.stringValue {
            case "left": return ":---"
            case "center": return ":---:"
            case "right": return "---:"
            default: return "---"
            }
        }
        let line = { (cells: [String]) in "| " + cells.joined(separator: " | ") + " |" }
        return ([line(header), "| " + aligns.joined(separator: " | ") + " |"] + rows.dropFirst().map(line))
            .joined(separator: "\n")
    }

    /// Inline content with marks. Marks are opened and closed per text node in schema order,
    /// which keeps nesting valid (`**_both_**`).
    static func inline(_ nodes: [PMNode]) -> String {
        var out = ""
        for node in nodes {
            switch node.type {
            case "text":
                var text = node.text ?? ""
                let names = Set((node.marks ?? []).map(\.type))
                if names.contains("code") { out += "`\(text)`"; continue }
                text = escape(text)
                if names.contains("underline") { text = "<u>\(text)</u>" }
                if names.contains("strike") { text = "~~\(text)~~" }
                if names.contains("italic") { text = "_\(text)_" }
                if names.contains("bold") { text = "**\(text)**" }
                if let link = node.marks?.first(where: { $0.type == "link" }) {
                    let href = link.attrs?["href"]?.stringValue ?? ""
                    let title = link.attrs?["title"]?.stringValue
                    text = "[\(text)](\(href)\(title.map { " \"\($0)\"" } ?? ""))"
                }
                out += text
            case "hardBreak": out += "\\\n"
            case "image":
                let src = node.attrs?["src"]?.stringValue ?? ""
                let alt = node.attrs?["alt"]?.stringValue ?? ""
                let title = node.attrs?["title"]?.stringValue
                out += "![\(escape(alt))](\(src)\(title.map { " \"\($0)\"" } ?? ""))"
            default: out += node.textContent
            }
        }
        return out
    }

    private static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "\\*_`[]<>|~".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
