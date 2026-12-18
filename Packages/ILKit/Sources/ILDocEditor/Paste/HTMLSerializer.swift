import Foundation
import ILDocModel

/// ProseMirror blocks → HTML for the pasteboard (copy, drag out): other apps get formatting, and
/// pasting back into an InterlinedList editor (here or on the website) keeps the structure.
public enum HTMLSerializer {

    public static func html(_ nodes: [PMNode]) -> String {
        nodes.map(block).joined()
    }

    static func block(_ node: PMNode) -> String {
        switch node.type {
        case "paragraph": return "<p>\(inline(node.children))</p>"
        case "heading":
            let level = min(max(Int(node.attrs?["level"]?.numberValue ?? 1), 1), 6)
            return "<h\(level)>\(inline(node.children))</h\(level)>"
        case "blockquote": return "<blockquote>\(html(node.children))</blockquote>"
        case "bulletList": return "<ul>\(html(node.children))</ul>"
        case "orderedList":
            let start = Int(node.attrs?["start"]?.numberValue ?? 1)
            return start == 1 ? "<ol>\(html(node.children))</ol>" : "<ol start=\"\(start)\">\(html(node.children))</ol>"
        case "taskList": return "<ul data-type=\"taskList\">\(html(node.children))</ul>"
        case "listItem": return "<li>\(html(node.children))</li>"
        case "taskItem":
            let checked = node.attrs?["checked"]?.boolValue ?? false
            return "<li data-type=\"taskItem\" data-checked=\"\(checked)\">\(html(node.children))</li>"
        case "codeBlock":
            let language = node.attrs?["language"]?.stringValue.map { " class=\"language-\(escape($0))\"" } ?? ""
            return "<pre><code\(language)>\(escape(node.textContent))</code></pre>"
        case "horizontalRule": return "<hr>"
        case "ilEmbed":
            let url = node.attrs?["url"]?.stringValue ?? ""
            let label = node.attrs?["label"]?.stringValue ?? url
            return "<div data-type=\"il-embed\" data-url=\"\(escape(url))\" data-label=\"\(escape(label))\"><a href=\"\(escape(url))\">\(escape(label))</a></div>"
        case "table": return "<table><tbody>\(html(node.children))</tbody></table>"
        case "tableRow": return "<tr>\(html(node.children))</tr>"
        case "tableCell", "tableHeader":
            let tag = node.type == "tableHeader" ? "th" : "td"
            let colspan = Int(node.attrs?["colspan"]?.numberValue ?? 1), rowspan = Int(node.attrs?["rowspan"]?.numberValue ?? 1)
            let spans = (colspan > 1 ? " colspan=\"\(colspan)\"" : "") + (rowspan > 1 ? " rowspan=\"\(rowspan)\"" : "")
            return "<\(tag)\(spans)>\(html(node.children))</\(tag)>"
        default: return node.isTextblock ? "<p>\(inline(node.children))</p>" : html(node.children)
        }
    }

    static func inline(_ nodes: [PMNode]) -> String {
        nodes.map { node -> String in
            switch node.type {
            case "text":
                var out = escape(node.text ?? "")
                for mark in node.marks ?? [] {
                    switch mark.type {
                    case "bold": out = "<strong>\(out)</strong>"
                    case "italic": out = "<em>\(out)</em>"
                    case "underline": out = "<u>\(out)</u>"
                    case "strike": out = "<s>\(out)</s>"
                    case "code": out = "<code>\(out)</code>"
                    case "link": out = "<a href=\"\(escape(mark.attrs?["href"]?.stringValue ?? ""))\">\(out)</a>"
                    default: break
                    }
                }
                return out
            case "hardBreak": return "<br>"
            case "image":
                let src = escape(node.attrs?["src"]?.stringValue ?? "")
                let alt = escape(node.attrs?["alt"]?.stringValue ?? "")
                return "<img src=\"\(src)\" alt=\"\(alt)\">"
            default: return ""
            }
        }.joined()
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
