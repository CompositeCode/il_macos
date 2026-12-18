import SwiftUI

/// Read-only rendering of a Markdown document: headings, paragraphs, lists, task items, quotes,
/// code blocks, rules and embeds (`[label](url "il-embed")` lines). Used by the Blog reader and previews.
public struct MarkdownDocumentView: View {
    let markdown: String
    let openLink: (URL) -> Void

    public init(_ markdown: String, openLink: @escaping (URL) -> Void = { _ in }) {
        self.markdown = markdown
        self.openLink = openLink
    }

    enum Block: Hashable {
        case heading(Int, String), paragraph(String), bullet(String), numbered(Int, String), task(Bool, String)
        case quote(String), code(String), rule, embed(label: String, url: String)
    }

    static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
        }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(raw); continue }
            if line.isEmpty { flush(); continue }
            if let match = line.firstMatch(of: /^\[(.*)\]\((\S+) "il-embed"\)$/) {
                flush(); blocks.append(.embed(label: String(match.1), url: String(match.2))); continue
            }
            if let match = line.firstMatch(of: /^(#{1,6})\s+(.*)$/) { flush(); blocks.append(.heading(match.1.count, String(match.2))); continue }
            if line == "---" || line == "***" { flush(); blocks.append(.rule); continue }
            if let match = line.firstMatch(of: /^[-*]\s+\[( |x|X)\]\s+(.*)$/) { flush(); blocks.append(.task(match.1 != " ", String(match.2))); continue }
            if let match = line.firstMatch(of: /^[-*+]\s+(.*)$/) { flush(); blocks.append(.bullet(String(match.1))); continue }
            if let match = line.firstMatch(of: /^(\d+)[.)]\s+(.*)$/) { flush(); blocks.append(.numbered(Int(match.1) ?? 1, String(match.2))); continue }
            if line.hasPrefix(">") { flush(); blocks.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))); continue }
            paragraph.append(line)
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(markdown).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    MarkdownText(text).font(level == 1 ? .largeTitle.bold() : level == 2 ? .title.bold() : .title3.bold())
                case .paragraph(let text): MarkdownText(text)
                case .bullet(let text): HStack(alignment: .firstTextBaseline) { Text("•"); MarkdownText(text) }
                case .numbered(let n, let text): HStack(alignment: .firstTextBaseline) { Text("\(n)."); MarkdownText(text) }
                case .task(let done, let text):
                    HStack(alignment: .firstTextBaseline) { Image(systemName: done ? "checkmark.square" : "square"); MarkdownText(text) }
                case .quote(let text):
                    MarkdownText(text).italic().padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
                case .code(let text):
                    Text(text).font(.body.monospaced()).textSelection(.enabled).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                case .rule: Divider()
                case .embed(let label, let url):
                    Button { if let link = URL(string: url) { openLink(link) } } label: {
                        Label(label.isEmpty ? url : label, systemImage: "rectangle.on.rectangle")
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("embed-card")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
