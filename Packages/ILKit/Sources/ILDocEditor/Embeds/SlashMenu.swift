import AppKit
import ILDocModel
import Observation
import SwiftUI

/// `/message`, `/list`, `/doc` and `/embed` at the start of a line (spec 7.3 Embeds): typing `/`
/// in an otherwise empty paragraph lists the commands; after a command, what follows searches the
/// person's items, and choosing one turns the paragraph into an `ilEmbed`. `/embed` takes a link.
public enum SlashCommand: String, CaseIterable, Sendable {
    case message, list, doc, embed

    var kind: EmbedKind? {
        switch self {
        case .message: .message
        case .list: .list
        case .doc: .document
        case .embed: nil
        }
    }

    var title: String {
        switch self {
        case .message: "Message"
        case .list: "List"
        case .doc: "Document"
        case .embed: "Embed a link"
        }
    }

    var hint: String {
        switch self {
        case .message: "Embed one of your messages"
        case .list: "Embed one of your lists"
        case .doc: "Embed one of your documents"
        case .embed: "Paste a message, list or document link"
        }
    }

    var symbol: String { kind?.symbol ?? "link" }
}

/// What's typed after the slash.
public struct SlashQuery: Equatable, Sendable {
    public var command: SlashCommand?
    /// Without a command: the letters typed so far (filters the command list).
    public var prefix: String
    /// After a command and a space: the search text (or the link, for `/embed`).
    public var query: String

    /// Parses a paragraph's whole text, or nil if it isn't a slash command.
    public static func parse(_ text: String) -> SlashQuery? {
        guard text.hasPrefix("/"), !text.contains("\n"), !text.contains(BlockRenderer.lineSeparator),
              !text.contains(BlockRenderer.objectReplacement) else { return nil }
        let body = text.dropFirst()
        if let space = body.firstIndex(of: " ") {
            guard let command = SlashCommand(rawValue: String(body[..<space]).lowercased()) else { return nil }
            return SlashQuery(command: command, prefix: "", query: String(body[body.index(after: space)...]))
        }
        guard body.allSatisfy({ $0.isLetter }) else { return nil }
        let word = String(body).lowercased()
        guard word.isEmpty || SlashCommand.allCases.contains(where: { $0.rawValue.hasPrefix(word) }) else { return nil }
        return SlashQuery(command: nil, prefix: word, query: "")
    }
}

@MainActor
@Observable
public final class SlashMenu {
    public enum Item: Equatable, Identifiable {
        case command(SlashCommand)
        case result(EmbedSuggestion)
        case link(String)

        public var id: String {
            switch self {
            case .command(let c): "command:\(c.rawValue)"
            case .result(let s): "result:\(s.url)"
            case .link(let url): "link:\(url)"
            }
        }
    }

    public private(set) var query: SlashQuery?
    public private(set) var items: [Item] = []
    public private(set) var isSearching = false
    public var selected = 0
    /// The paragraph the command is typed in (relative to the bridge's scope).
    private(set) var path: [Int]?
    @ObservationIgnored weak var bridge: DocumentModelBridge?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var dismissed: SlashQuery?
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored var debounce: Duration = .milliseconds(120)

    init(bridge: DocumentModelBridge) { self.bridge = bridge }

    /// Open when there's a query that wasn't dismissed with Escape.
    public var isOpen: Bool { query != nil && query != dismissed }

    /// After every change and selection change: is the caret at the end of a `/…` paragraph?
    func update() {
        let next = currentQuery()
        guard next?.0 != query || next?.1 != path else { return }
        query = next?.0
        path = next?.1
        if query == nil { dismissed = nil }
        selected = 0
        refreshItems()
        showOrHide()
    }

    private func currentQuery() -> (SlashQuery, [Int])? {
        guard let bridge, bridge.embeds != nil, !bridge.document.isReadOnly, !bridge.isComposing else { return nil }
        let range = bridge.selectedRange
        guard range.length == 0, let pos = bridge.position(at: range.location),
              let block = bridge.tree[path: pos.block], block.type == "paragraph", pos.offset == block.inlineLength,
              bridge.isRuleContext(pos.block),
              let parsed = SlashQuery.parse(LineRenderer.plainText(block)) else { return nil }
        return (parsed, pos.block)
    }

    private func refreshItems() {
        search?.cancel()
        isSearching = false
        guard let query else { items = []; return }
        switch query.command {
        case nil:
            items = SlashCommand.allCases.filter { query.prefix.isEmpty || $0.rawValue.hasPrefix(query.prefix) }.map(Item.command)
        case .embed:
            let url = query.query.trimmingCharacters(in: .whitespaces)
            items = EmbedKind.of(url) != nil && url.hasPrefix("http") ? [.link(url)] : []
        case .some(let command):
            guard let kind = command.kind, let provider = bridge?.embeds else { items = []; return }
            isSearching = true
            let text = query.query
            let delay = debounce
            search = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                let results = await provider.search(kind, query: text)
                guard !Task.isCancelled, let self, self.query == query else { return }
                self.items = results.map(Item.result)
                self.selected = 0
                self.isSearching = false
            }
        }
    }

    // MARK: Keys (DocTextView routes them here while the menu is open)

    public func move(by delta: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + delta + items.count) % items.count
    }

    /// Return / Tab: chooses the selected item. False if there's nothing to choose.
    @discardableResult
    public func choose(_ index: Int? = nil) -> Bool {
        let i = index ?? selected
        guard isOpen, items.indices.contains(i), let bridge, let path else { return false }
        switch items[i] {
        case .command(let command):
            bridge.replaceParagraphText(at: path, with: "/\(command.rawValue) ")
        case .result(let suggestion):
            close()
            bridge.replaceParagraphWithEmbed(at: path, url: suggestion.url, label: suggestion.title)
        case .link(let url):
            close()
            bridge.replaceParagraphWithEmbed(at: path, url: url, label: nil)
        }
        return true
    }

    /// Escape: hides the menu until the text changes.
    public func dismiss() {
        dismissed = query
        hidePopover()
    }

    private func close() {
        dismissed = query
        hidePopover()
    }

    // MARK: The popover

    private func showOrHide() {
        guard isOpen, let bridge, bridge.textView.window != nil else { hidePopover(); return }
        let view = bridge.textView
        var caret = NSRect(x: 40, y: 20, width: 1, height: 18)
        if let range = bridge.textRange(NSRange(location: view.selectedRange().location, length: 0)), let layout = view.textLayoutManager {
            layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in caret = frame; return false }
        }
        let origin = view.textContainerOrigin
        let anchor = caret.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: 0)
        if let popover, popover.isShown {
            popover.positioningRect = anchor
            return
        }
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: SlashMenuList(menu: self))
        popover.show(relativeTo: anchor, of: view, preferredEdge: .maxY)
        self.popover = popover
    }

    private func hidePopover() {
        popover?.close()
        popover = nil
    }
}

/// The popover's list: commands with hints, or search results.
struct SlashMenuList: View {
    let menu: SlashMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if menu.items.isEmpty {
                Text(emptyText).font(.callout).foregroundStyle(.secondary).padding(8)
            }
            ForEach(Array(menu.items.enumerated()), id: \.element.id) { index, item in
                row(item)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == menu.selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .onTapGesture { menu.choose(index) }
                    .accessibilityAddTraits(index == menu.selected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(6)
        .frame(width: 300)
        .accessibilityIdentifier("slash-menu")
    }

    private var emptyText: String {
        if menu.isSearching { return "Searching…" }
        if menu.query?.command == .embed { return SlashCommand.embed.hint }
        if menu.query?.command == .message && (menu.query?.query ?? "").isEmpty { return "Type to search your messages" }
        return "Nothing found"
    }

    @ViewBuilder
    private func row(_ item: SlashMenu.Item) -> some View {
        switch item {
        case .command(let command):
            Label {
                VStack(alignment: .leading) {
                    Text("/\(command.rawValue)").font(.body.monospaced())
                    Text(command.hint).font(.caption).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: command.symbol) }
        case .result(let suggestion):
            Label {
                VStack(alignment: .leading) {
                    Text(suggestion.title).lineLimit(1)
                    if !suggestion.subtitle.isEmpty { Text(suggestion.subtitle).font(.caption).foregroundStyle(.secondary) }
                }
            } icon: { Image(systemName: suggestion.kind.symbol) }
        case .link(let url):
            Label("Embed \(url)", systemImage: "link").lineLimit(1)
        }
    }
}

extension DocumentModelBridge {
    /// Replaces a paragraph's text (choosing a command completes it to `/list `).
    func replaceParagraphText(at path: [Int], with text: String) {
        guard let block = root[path: path], let start = offset(for: TextPosition(block: path, offset: 0)) else { return }
        textView.setSelectedRange(NSRange(location: start, length: block.inlineLength))
        suppressInputRules = true
        defer { suppressInputRules = false }
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    /// The slash command's paragraph becomes an embed; the caret goes to the paragraph after it.
    public func replaceParagraphWithEmbed(at path: [Int], url: String, label: String?) {
        var attrs: [String: JSONValue] = ["url": .string(url)]
        if let label, !label.isEmpty { attrs["label"] = .string(label) }
        run { root in
            root.update(at: path) { $0.content = nil }
            return EditorCommands.insertBlock(&root, PMNode(type: "ilEmbed", attrs: attrs), at: TextPosition(block: path, offset: 0))
        }
    }
}
