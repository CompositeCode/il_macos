import ILCore
import SwiftUI

/// Starts Send to… with a source and a destination (set by `sendToDropHost`, used by drop targets).
public struct StartSendTo {
    let action: @MainActor (SendSource, SendDestination) -> Void

    public init(_ action: @escaping @MainActor (SendSource, SendDestination) -> Void) { self.action = action }

    @MainActor public func callAsFunction(_ source: SendSource, _ destination: SendDestination) { action(source, destination) }
}

public extension EnvironmentValues {
    /// Set by `sendToDropHost`; `nil` where nothing can present Send to….
    @Entry var startSendTo: StartSendTo?
}

/// A drop on a list or document, waiting for its Send to… sheet.
struct PendingSendTo: Identifiable {
    let id = UUID()
    var source: SendSource
    var destination: SendDestination
}

/// Presents Send to… for drops on the targets inside it (SPECIFICATION.md 12, "Other ways in").
struct SendToDropHost: ViewModifier {
    let open: (String) -> Void
    @State private var pending: PendingSendTo?

    func body(content: Content) -> some View {
        content
            .environment(\.startSendTo, StartSendTo { source, destination in
                pending = PendingSendTo(source: source, destination: destination)
            })
            .sheet(item: $pending) { item in
                SendToSheet(source: item.source, destination: item.destination, open: open)
            }
    }
}

/// Accepts dragged messages, rows and lists (`SendDragItem`) and starts Send to… into `destination`.
struct SendToDropTarget: ViewModifier {
    @Environment(\.startSendTo) private var startSendTo
    let destination: SendDestination
    let isEnabled: Bool
    @State private var targeted = false

    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled { target(content) } else { content }
    }

    private func target(_ content: Content) -> some View {
        content
            .dropDestination(for: SendDragItem.self) { items, _ in
                guard let startSendTo, let source = SendDragItem.source(merging: items), source.canDrop(into: destination) else { return false }
                // Present after the drag session ends.
                Task { @MainActor in startSendTo(source, destination) }
                return true
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                }
            }
    }
}

public extension View {
    /// Hosts the Send to… sheet for drop targets inside this view. `open` opens a route after sending.
    func sendToDropHost(open: @escaping (String) -> Void = { _ in }) -> some View {
        modifier(SendToDropHost(open: open))
    }

    /// Makes this view a place to drop messages, rows or lists to send them into `destination`.
    func sendToDropTarget(_ destination: SendDestination, isEnabled: Bool = true) -> some View {
        modifier(SendToDropTarget(destination: destination, isEnabled: isEnabled))
    }

    /// Lets this view be dragged onto a list or document to start Send to… with it.
    func sendToDraggable(_ item: SendDragItem, isEnabled: Bool = true, title: String) -> some View {
        modifier(SendToDragSource(item: item, isEnabled: isEnabled, title: title))
    }
}

struct SendToDragSource: ViewModifier {
    let item: SendDragItem
    let isEnabled: Bool
    let title: String

    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled {
            content.draggable(item) {
                Label(title, systemImage: item.kind == .list ? "tablecells" : item.kind == .row ? "list.bullet.rectangle" : "text.bubble")
                    .lineLimit(1)
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        } else {
            content
        }
    }
}

/// Recent lists and documents in the sidebar, each a drop target for Send to… and a way to open it.
public struct RecentSendTargetsSection: View {
    @Environment(Session.self) private var session
    let openList: (String) -> Void
    let openDocument: (String) -> Void
    let limit: Int
    @State private var lists: [ListItem] = []
    @State private var documents: [DocumentItem] = []

    public init(limit: Int = 5, openList: @escaping (String) -> Void, openDocument: @escaping (String) -> Void) {
        self.limit = limit
        self.openList = openList
        self.openDocument = openDocument
    }

    public var body: some View {
        Section("Recent") {
            ForEach(lists.prefix(limit)) { list in
                Button { openList(list.id) } label: { Label(list.title, systemImage: "tablecells").lineLimit(1) }
                    .buttonStyle(.plain)
                    .sendToDropTarget(.intoList(id: list.id))
                    .help("Open, or drop messages, rows or lists here to send them to “\(list.title)”")
                    .accessibilityIdentifier("sidebar-recent-list-\(list.title)")
            }
            ForEach(documents.prefix(limit)) { document in
                Button { openDocument(document.id) } label: { Label(document.title, systemImage: "doc.richtext").lineLimit(1) }
                    .buttonStyle(.plain)
                    .sendToDropTarget(.intoDocument(id: document.id, afterHeading: nil))
                    .help("Open, or drop messages, rows or lists here to send them to “\(document.title)”")
                    .accessibilityIdentifier("sidebar-recent-document-\(document.title)")
            }
        }
        .task { await load() }
    }

    /// Most recently updated lists and documents the person can edit.
    private func load() async {
        let allLists = (try? await session.lists.lists()) ?? []
        lists = Array(allLists.filter(\.canEditRows).sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(limit))
        let allDocuments = (try? await session.documents.list(scope: .mine).items) ?? []
        documents = Array(allDocuments.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(limit))
    }
}
