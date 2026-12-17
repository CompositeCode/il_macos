import ILCore
import ILDesign
import Observation
import SwiftUI

/// Unread count for the sidebar and Dock badge, kept live by realtime (SPECIFICATION.md 11).
@MainActor
@Observable
public final class NotificationBadge {
    public private(set) var unread = 0
    @ObservationIgnored private var listener: UUID?
    @ObservationIgnored private weak var session: Session?

    public init() {}

    public func attach(_ session: Session) async {
        if let listener, let old = self.session { old.hub.stopListening(listener) }
        self.session = session
        listener = session.hub.listen("notification.") { [weak self] _ in
            Task { await self?.refresh() }
        }
        session.hub.listen("realtime.connected") { [weak self] _ in Task { await self?.refresh() } }
        await refresh()
    }

    public func refresh() async {
        guard let session else { return }
        if let count = try? await session.notifications.unreadCount() { unread = count }
    }
}

/// The notification inbox with filters and routing to each item (SPECIFICATION.md 11.1).
public struct InboxScreen: View {
    @Environment(Session.self) private var session
    let badge: NotificationBadge
    let open: (String) -> Void
    @State private var items: [NotificationItem] = []
    @State private var filter = "all"
    @State private var error: ILError?
    @State private var listener: UUID?

    public init(badge: NotificationBadge, open: @escaping (String) -> Void) {
        self.badge = badge
        self.open = open
    }

    private var visible: [NotificationItem] {
        switch filter {
        case "all": items
        case "unread": items.filter(\.isUnread)
        default: items.filter { $0.group == filter }
        }
    }

    public var body: some View {
        List {
            if let error { ErrorBanner(error) { Task { await load() } } }
            ForEach(visible) { item in
                row(item)
                    .contextMenu {
                        Button(item.isUnread ? "Mark as Read" : "Mark as Unread") { Task { await mark(item, item.isUnread ? "read" : "unread") } }
                        Button("Archive") { Task { await mark(item, "archived") } }
                    }
            }
        }
        .overlay { if visible.isEmpty && error == nil { PlaceholderView("You're all caught up", systemImage: "bell") } }
        .navigationTitle("Notifications")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Filter", selection: $filter) {
                    Text("All").tag("all")
                    Text("Unread").tag("unread")
                    Text("Mentions").tag("mentions")
                    Text("Follows").tag("follows")
                    Text("Messages").tag("messages")
                    Text("Lists & Documents").tag("lists-documents")
                    Text("Account").tag("account")
                }
                .accessibilityIdentifier("inbox-filter")
            }
            ToolbarItem {
                Button("Mark All as Read") { Task { await markAll() } }
                    .disabled(!items.contains(where: \.isUnread))
                    .accessibilityIdentifier("mark-all-read")
            }
        }
        .task {
            await load()
            listener = session.hub.listen("notification.created") { _ in Task { await load() } }
        }
        .onDisappear { if let listener { session.hub.stopListening(listener) } }
    }

    private func row(_ item: NotificationItem) -> some View {
        Button {
            Task {
                if item.isUnread { await mark(item, "read") }
                open(item.route)
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(item.isUnread ? Color.accentColor : .clear).frame(width: 8, height: 8).padding(.top, 6)
                AvatarView(name: item.actors.first?.displayName ?? "?", size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).fontWeight(item.isUnread ? .semibold : .regular)
                    if let body = item.body { Text(body).lineLimit(2).foregroundStyle(.secondary) }
                    TimeLabel(item.createdAt).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("notification-\(item.id)")
        .accessibilityValue(item.isUnread ? "unread" : "read")
    }

    private func load() async {
        do {
            items = try await session.notifications.list().items
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    private func mark(_ item: NotificationItem, _ state: String) async {
        do {
            let updated = try await session.notifications.mark(item.id, state: state)
            if state == "archived" { items.removeAll { $0.id == item.id } }
            else if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = updated }
            await badge.refresh()
        } catch {
            self.error = ILError.from(error)
        }
    }

    private func markAll() async {
        do {
            try await session.notifications.markAllRead()
            await load()
            await badge.refresh()
        } catch {
            self.error = ILError.from(error)
        }
    }
}
