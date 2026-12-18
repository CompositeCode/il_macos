import Foundation
import ILCore
import ILDocModel

/// What an `ilEmbed` points at.
public enum EmbedKind: String, Sendable, CaseIterable {
    case message, list, document

    /// The kind of an InterlinedList link, or nil for anything that can't be embedded.
    public static func of(_ url: String) -> EmbedKind? {
        switch AppRoute.parse(url) {
        case .message: return .message
        case .list: return .list
        case .document: return .document
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .message: "text.bubble"
        case .list: "list.bullet.rectangle"
        case .document: "doc.text"
        }
    }
}

/// A live card's content (spec 7.3 Embeds).
public struct EmbedCard: Equatable, Sendable {
    public var kind: EmbedKind
    public var title: String
    public var subtitle: String
    public init(kind: EmbedKind, title: String, subtitle: String) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
    }
}

/// One result of `/message`, `/list` or `/doc`.
public struct EmbedSuggestion: Equatable, Sendable, Identifiable {
    public var id: String { url }
    public var kind: EmbedKind
    public var title: String
    public var subtitle: String
    public var url: String
    public init(kind: EmbedKind, title: String, subtitle: String, url: String) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.url = url
    }
}

/// Pasting an InterlinedList link: **Embed** (Enter), **Insert content** or **Keep link**.
public enum LinkPasteChoice: Sendable, Equatable { case embed, insertContent, keepLink }

/// Loads, finds and opens what embeds point at. The app's implementation goes through the
/// link router's object loaders (`SessionEmbedProvider`); tests use fakes.
@MainActor
public protocol EmbedProvider: AnyObject {
    /// The card for an embed, or nil if it can't be loaded (deleted, no access).
    func card(for url: String) async -> EmbedCard?
    /// Opens the embedded item (its window, or the website).
    func open(url: String)
    /// The person's items of `kind` matching `query` (slash commands).
    func search(_ kind: EmbedKind, query: String) async -> [EmbedSuggestion]
    /// The item's content as blocks, for **Insert content**.
    func content(for url: String) async -> [PMNode]?
}

/// The signed-in session's loaders: messages, lists and documents through their services.
@MainActor
public final class SessionEmbedProvider: EmbedProvider {
    private let session: Session
    private let openRoute: (AppRoute) -> Void
    private var cards: [String: EmbedCard] = [:]

    public init(session: Session, open: @escaping (AppRoute) -> Void) {
        self.session = session
        self.openRoute = open
    }

    public static let base = "https://interlinedlist.com"

    public func card(for url: String) async -> EmbedCard? {
        if let cached = cards[url] { return cached }
        let loaded: EmbedCard?
        do {
            switch AppRoute.parse(url) {
            case .message(_, let id):
                let message = try await session.messages.message(id)
                let author = message.author.map { "\($0.displayName) (@\($0.handle))" } ?? "Message"
                loaded = EmbedCard(kind: .message, title: author, subtitle: Self.excerpt(message.content))
            case .list(let id):
                let list = try await session.lists.list(id)
                let rows = list.rowCount == 1 ? "1 row" : "\(list.rowCount) rows"
                loaded = EmbedCard(kind: .list, title: list.title, subtitle: [rows, list.description].compactMap { $0 }.joined(separator: " · "))
            case .document(let id):
                let document = try await session.documents.document(id)
                let words = document.wordCount.map { "\($0) words" }
                loaded = EmbedCard(kind: .document, title: document.title.isEmpty ? "Untitled" : document.title,
                                   subtitle: ["Document", words].compactMap { $0 }.joined(separator: " · "))
            default:
                loaded = nil
            }
        } catch {
            loaded = nil
        }
        if let loaded { cards[url] = loaded }
        return loaded
    }

    public func open(url: String) {
        if let route = AppRoute.parse(url) { openRoute(route) }
    }

    public func search(_ kind: EmbedKind, query: String) async -> [EmbedSuggestion] {
        let q = query.trimmingCharacters(in: .whitespaces)
        do {
            switch kind {
            case .message:
                guard !q.isEmpty else { return [] }
                return try await session.messages.search(q).prefix(8).map { message in
                    EmbedSuggestion(kind: .message, title: Self.excerpt(message.content, limit: 80),
                                    subtitle: message.author.map { "@\($0.handle)" } ?? "",
                                    url: Self.messageURL(message))
                }
            case .list:
                return try await session.lists.lists(scope: "mine", query: q.isEmpty ? nil : q).prefix(8).map { list in
                    EmbedSuggestion(kind: .list, title: list.title, subtitle: "\(list.rowCount) rows", url: "\(Self.base)/lists/\(list.id)")
                }
            case .document:
                return try await session.documents.list(scope: .mine, query: q.isEmpty ? nil : q, limit: 8).items.map { document in
                    EmbedSuggestion(kind: .document, title: document.title, subtitle: "Document", url: "\(Self.base)/docs/\(document.id)")
                }
            }
        } catch {
            return []
        }
    }

    public func content(for url: String) async -> [PMNode]? {
        do {
            switch AppRoute.parse(url) {
            case .message(_, let id):
                let message = try await session.messages.message(id)
                return message.content.components(separatedBy: "\n\n").map { paragraph in
                    let lines = paragraph.components(separatedBy: "\n")
                    var content: [PMNode] = []
                    for (i, line) in lines.enumerated() {
                        if i > 0 { content.append(PMNode(type: "hardBreak")) }
                        if !line.isEmpty { content.append(.text(line)) }
                    }
                    return PMNode(type: "paragraph", content: content)
                }
            case .document(let id):
                guard case .text(let html) = try await session.documents.export(id, format: "html") else { return nil }
                let blocks = HTMLImporter.blocks(fromHTML: html)
                return blocks.isEmpty ? nil : blocks
            case .list(let id):
                let list = try await session.lists.list(id)
                let link = EditorCommands.linkMark(href: url)
                var blocks = [PMNode(type: "paragraph", content: [.text(list.title, marks: [link])])]
                if let description = list.description, !description.isEmpty { blocks.append(PMNode(type: "paragraph", content: [.text(description)])) }
                return blocks
            default:
                return nil
            }
        } catch {
            return nil
        }
    }

    static func messageURL(_ message: MessageItem) -> String {
        if message.route.hasPrefix("http") { return message.route }
        if message.route.hasPrefix("/") { return base + message.route }
        return "\(base)/@\(message.author?.handle ?? "_")/m/\(message.id)"
    }

    static func excerpt(_ text: String, limit: Int = 140) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}
