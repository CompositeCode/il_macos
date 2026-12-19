import ILCore
import ILDesign
import SwiftUI

/// Direct messages: the Inbox and Trash beside the open conversation (SPECIFICATION.md 9).
public struct DirectMessagesScreen: View {
    @Environment(Session.self) private var session
    let openProfile: (String) -> Void
    let badge: DMUnreadBadge?
    let startWith: String?
    @State private var list = ConversationListModel()
    @State private var selection: String?
    @State private var showingNew = false
    @State private var startError: ILError?

    /// - Parameters:
    ///   - openProfile: opens a person's profile by handle.
    ///   - badge: refreshed after reading, so the sidebar and Dock update at once.
    ///   - startConversationWith: a user ID to open (or start) a one-to-one conversation with,
    ///     as the **Message** button on a profile does.
    public init(openProfile: @escaping (String) -> Void, badge: DMUnreadBadge? = nil, startConversationWith userID: String? = nil) {
        self.openProfile = openProfile
        self.badge = badge
        self.startWith = userID
    }

    public var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 240, idealWidth: 290, maxWidth: 380)
            detail
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Direct Messages")
        .toolbar {
            ToolbarItem {
                Button {
                    showingNew = true
                } label: {
                    Label("New Message", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n", modifiers: [.control, .command])
                .help(session.can(\.sendDm) ? "New message (⌃⌘N)" : "Verify your email address to send messages.")
                .accessibilityIdentifier("dm-new")
            }
        }
        .sheet(isPresented: $showingNew) {
            NewConversationSheet { conversation in open(conversation) }
        }
        .task {
            list.attach(session)
            await list.reload()
            if let startWith { await start(with: startWith) }
        }
        .onDisappear { list.detach() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Direct Messages")
        .accessibilityIdentifier("dm-screen")
    }

    // MARK: Sidebar

    private var sidebar: some View {
        @Bindable var list = list
        return VStack(spacing: 0) {
            Picker("Folder", selection: Binding(get: { list.folder }, set: { show($0) })) {
                ForEach(DMFolder.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            .accessibilityIdentifier("dm-folder")
            TextField("Search conversations", text: $list.search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
                .accessibilityIdentifier("dm-search")
            if let error = startError ?? list.error {
                ErrorBanner(error) {
                    startError = nil
                    Task { await list.reload() }
                }
                .padding(.horizontal, 8)
            }
            List(selection: $selection) {
                if list.folder == .trash {
                    Section("Conversations You Left") { conversationRows }
                    Section("Deleted Messages") { trashedRows }
                } else {
                    conversationRows
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if list.folder == .inbox && list.visible.isEmpty && !list.isLoading && list.error == nil {
                    PlaceholderView(list.search.isEmpty ? "No conversations" : "No matches", systemImage: "bubble.left.and.bubble.right",
                                    message: list.search.isEmpty ? "Start one with New Message (⌃⌘N)." : nil)
                }
            }
        }
    }

    @ViewBuilder private var conversationRows: some View {
        ForEach(list.visible) { conversation in
            ConversationRow(conversation: conversation, me: session.me.id)
                .tag(conversation.id)
                .onAppear { if conversation.id == list.visible.last?.id { Task { await list.loadMore() } } }
        }
    }

    @ViewBuilder private var trashedRows: some View {
        if list.trashedMessages.isEmpty {
            Text("Messages you delete stay here for 30 days.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(list.trashedMessages) { item in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.conversationTitle(me: session.me.id)).font(.caption).fontWeight(.semibold)
                    Spacer()
                    if let deleted = item.deletedAt {
                        TimeLabel(deleted).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(item.message.deleted ? "This message was unsent." : item.message.body).lineLimit(3)
                Button("Restore Message") { Task { await list.restore(item) } }
                    .controlSize(.small)
                    .accessibilityIdentifier("dm-restore")
            }
            .padding(.vertical, 2)
            .selectionDisabled()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dm-trashed-\(item.id)")
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let selection {
            ConversationView(
                conversationID: selection,
                openProfile: openProfile,
                onChange: { conversation in
                    list.upsert(conversation)
                    Task { await badge?.refresh() }
                },
                onLeft: {
                    list.remove(selection)
                    self.selection = nil
                }
            )
            .id(selection)
        } else {
            PlaceholderView("Direct Messages", systemImage: "bubble.left.and.bubble.right",
                            message: "Private conversations with one person or a group of up to \(DMLimits.groupParticipants). They never appear in a timeline.")
        }
    }

    /// Switches between Inbox and Trash.
    private func show(_ folder: DMFolder, keeping kept: String? = nil) {
        guard folder != list.folder else { return }
        list.folder = folder
        selection = kept
        Task { await list.reload() }
    }

    private func open(_ conversation: DMConversation) {
        show(.inbox, keeping: conversation.id)
        list.upsert(conversation)
        selection = conversation.id
    }

    /// Opens or starts a one-to-one conversation, explaining when the person can't be messaged.
    private func start(with userID: String) async {
        do {
            let eligibility = try await session.directMessages.eligibility(userID)
            guard eligibility.allowed else {
                startError = ILError(kind: .api(status: 403, code: "dm_not_allowed"), message: eligibility.explanation ?? "You can't message this person.")
                return
            }
            open(try await session.directMessages.start(with: [userID]).conversation)
        } catch {
            startError = ILError.from(error)
        }
    }
}

/// A conversation in the list: avatars, name, preview, time, unread dot and muted glyph.
struct ConversationRow: View {
    let conversation: DMConversation
    let me: String

    var body: some View {
        HStack(spacing: 8) {
            StackedAvatars(people: conversation.otherParticipants, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(conversation.displayTitle)
                        .fontWeight(conversation.unread > 0 ? .semibold : .regular)
                        .lineLimit(1)
                    if conversation.isMuted() {
                        Image(systemName: "bell.slash").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Muted")
                    }
                    Spacer(minLength: 4)
                    TimeLabel(conversation.lastMessageAt ?? conversation.createdAt).font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    if conversation.unread > 0 {
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                            .accessibilityLabel("\(conversation.unread) unread")
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityValue(conversation.unread > 0 ? "unread" : "read")
        .accessibilityIdentifier("dm-conversation-\(conversation.displayTitle)")
    }

    private var preview: String {
        guard let last = conversation.lastMessage else { return "No messages yet" }
        let text = last.excerpt.isEmpty ? (last.mediaCount > 0 ? "Sent \(last.mediaCount == 1 ? "an image" : "\(last.mediaCount) images")" : "Message unsent") : last.excerpt
        if last.senderID == me { return "You: \(text)" }
        if conversation.isGroup, let sender = conversation.participant(last.senderID) {
            return "\(sender.displayName ?? sender.name): \(text)"
        }
        return text
    }
}
