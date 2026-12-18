import AppKit
import Foundation
import ILCore
import Observation

/// Unread DM count for the sidebar and Dock badge, kept live by `dm.unread_count` (SPECIFICATION.md 9.1).
@MainActor
@Observable
public final class DMUnreadBadge {
    /// Unread messages (muted conversations excluded).
    public private(set) var unread = 0
    /// Conversations with unread messages.
    public private(set) var conversations = 0
    @ObservationIgnored private var listeners: [UUID] = []
    @ObservationIgnored private weak var session: Session?

    public init() {}

    public func attach(_ session: Session) async {
        if let old = self.session { listeners.forEach(old.hub.stopListening) }
        self.session = session
        listeners = [
            session.hub.listen("dm.unread_count") { [weak self] _ in Task { await self?.refresh() } },
            session.hub.listen("realtime.connected") { [weak self] _ in Task { await self?.refresh() } },
        ]
        await refresh()
    }

    public func refresh() async {
        guard let session, let count = try? await session.directMessages.unreadCount() else { return }
        unread = count.unread
        conversations = count.conversations
    }
}

/// The conversation list (Inbox or Trash) with client-side search (SPECIFICATION.md 9.1).
@MainActor
@Observable
final class ConversationListModel {
    var folder: DMFolder = .inbox
    var search = ""
    private(set) var conversations: [DMConversation] = []
    private(set) var trashedMessages: [DMTrashedMessage] = []
    private(set) var hasMore = false
    private(set) var isLoading = false
    var error: ILError?

    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var listeners: [UUID] = []
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var pendingReload: Task<Void, Never>?

    /// Search by participant name, handle or group name over what's loaded.
    var visible: [DMConversation] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return conversations }
        return conversations.filter { conversation in
            conversation.displayTitle.lowercased().contains(query)
                || conversation.otherParticipants.contains { ($0.handle ?? "").lowercased().hasPrefix(query.trimmingCharacters(in: ["@"])) }
        }
    }

    func attach(_ session: Session) {
        self.session = session
        listeners.forEach(session.hub.stopListening)
        listeners = [
            // New messages anywhere change previews, order and unread dots.
            session.hub.listen("dm.unread_count") { [weak self] _ in self?.scheduleReload() },
            session.hub.listen("dm.message.") { [weak self] _ in self?.scheduleReload() },
            session.hub.listen("realtime.connected") { [weak self] _ in self?.scheduleReload() },
        ]
    }

    func detach() {
        if let session { listeners.forEach(session.hub.stopListening) }
        listeners = []
        pendingReload?.cancel()
    }

    /// Coalesces bursts of hints into one reload.
    private func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    func reload() async {
        guard let session else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await session.directMessages.conversations(folder)
            conversations = page.items
            cursor = page.nextCursor
            hasMore = page.hasMore
            if folder == .trash {
                trashedMessages = try await session.directMessages.trashedMessages().items
            }
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    func loadMore() async {
        guard let session, hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await session.directMessages.conversations(folder, cursor: cursor)
            let known = Set(conversations.map(\.id))
            conversations += page.items.filter { !known.contains($0.id) }
            cursor = page.nextCursor
            hasMore = page.hasMore
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Puts a started or updated conversation in place (or at the top of the Inbox).
    func upsert(_ conversation: DMConversation) {
        if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
            conversations[index] = conversation
        } else if folder == (conversation.left ? .trash : .inbox) {
            conversations.insert(conversation, at: 0)
        }
    }

    func remove(_ id: String) {
        conversations.removeAll { $0.id == id }
    }

    func restore(_ item: DMTrashedMessage) async {
        guard let session else { return }
        do {
            _ = try await session.directMessages.restore(item.id)
            trashedMessages.removeAll { $0.id == item.id }
        } catch {
            self.error = ILError.from(error)
        }
    }
}

/// One open conversation: messages (oldest first), live updates, typing, read state and actions
/// (SPECIFICATION.md 9.3, 9.4).
@MainActor
@Observable
final class ConversationModel {
    let id: String
    private(set) var conversation: DMConversation?
    /// Oldest first, so the newest is at the bottom.
    private(set) var messages: [DMMessage] = []
    private(set) var hasOlder = false
    private(set) var isLoading = false
    private(set) var isSending = false
    /// User ID → when their typing indicator expires.
    private(set) var typing: [String: Date] = [:]
    var replyingTo: DMMessage?
    var error: ILError?

    @ObservationIgnored let session: Session
    @ObservationIgnored private var olderCursor: String?
    @ObservationIgnored private var listeners: [UUID] = []
    @ObservationIgnored private var throttle = TypingThrottle()
    @ObservationIgnored private var pendingSend: DMSendRequest?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored var onConversationChange: (DMConversation) -> Void = { _ in }

    init(id: String, session: Session) {
        self.id = id
        self.session = session
    }

    var me: String { session.me.id }
    var channel: String { "dm/\(id)" }
    private var owner: String { "dm-conversation-\(id)" }

    // MARK: Lifecycle

    func start() async {
        session.requestChannels([channel], for: owner)
        listeners = [
            session.hub.listen("dm.") { [weak self] event in self?.handle(event) },
            session.hub.listen("realtime.connected") { [weak self] _ in Task { await self?.catchUp() } },
        ]
        await load()
    }

    func stop() {
        listeners.forEach(session.hub.stopListening)
        listeners = []
        session.releaseChannels(for: owner)
        refreshTask?.cancel()
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let conversation = session.directMessages.conversation(id)
            async let page = session.directMessages.messages(in: id)
            let (loaded, newest) = try await (conversation, page)
            setConversation(loaded)
            messages = newest.items.reversed()
            olderCursor = newest.nextCursor
            hasOlder = newest.hasMore
            error = nil
            await markRead()
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Scrolling up loads older messages (only with cursors the server returned).
    func loadOlder() async {
        guard hasOlder, !isLoading, let cursor = olderCursor else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await session.directMessages.messages(in: id, cursor: cursor)
            merge(page.items)
            olderCursor = page.nextCursor
            hasOlder = page.hasMore
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Fetches everything newer than what's on screen, then the conversation for read receipts.
    func catchUp() async {
        do {
            if let newest = messages.last?.id {
                var after = newest
                while true {
                    let page = try await session.directMessages.messages(in: id, after: after)
                    merge(page.items)
                    guard page.hasMore, let last = page.items.last?.id else { break }
                    after = last
                }
            } else {
                let page = try await session.directMessages.messages(in: id)
                merge(page.items)
                olderCursor = page.nextCursor
                hasOlder = page.hasMore
            }
            setConversation(try await session.directMessages.conversation(id))
            await markRead()
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Re-reads the newest page to pick up edits, reactions and unsends (there's no single-message GET).
    private func refreshRecent() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            if let page = try? await session.directMessages.messages(in: id) { merge(page.items) }
        }
    }

    private func merge(_ incoming: [DMMessage]) {
        guard !incoming.isEmpty else { return }
        var byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for message in incoming { byID[message.id] = message }
        messages = byID.values.sorted { ($0.createdAt ?? .distantPast, $0.id) < ($1.createdAt ?? .distantPast, $1.id) }
    }

    private func setConversation(_ conversation: DMConversation) {
        self.conversation = conversation
        onConversationChange(conversation)
    }

    // MARK: Realtime

    private func handle(_ event: RealtimeEvent) {
        let forThis = event.channel == channel || event.channel.hasPrefix(channel + "/")
            || event.data?["conversation_id"]?.stringValue == id
        guard forThis else { return }
        let messageID = event.id ?? event.data?["id"]?.stringValue
        switch event.type {
        case "dm.message.created":
            Task { await catchUp() }
        case "dm.message.updated":
            refreshRecent()
        case "dm.message.deleted":
            if let messageID, let index = messages.firstIndex(where: { $0.id == messageID }) {
                messages[index].deleted = true
                messages[index].body = ""
            }
            refreshRecent()
        case "dm.reaction":
            // Own reactions are already applied.
            if event.data?["user_id"]?.stringValue != me { refreshRecent() }
        case "dm.read":
            guard let user = event.data?["user_id"]?.stringValue,
                  let marker = event.data?["last_read_message_id"]?.stringValue, var conversation else { return }
            conversation.applyRead(userID: user, lastReadMessageID: marker)
            self.conversation = conversation
        case "dm.typing":
            guard let user = event.data?["user_id"]?.stringValue, user != me else { return }
            showTyping(user)
        default:
            break
        }
    }

    /// "@x is typing…" for 6 s after each event.
    private func showTyping(_ user: String) {
        let until = Date.now.addingTimeInterval(DMLimits.typingDisplay)
        typing[user] = until
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(DMLimits.typingDisplay))
            guard let self, let current = typing[user], current <= .now else { return }
            typing[user] = nil
        }
    }

    var typingNames: [String] {
        typing.keys.sorted().compactMap { id in
            conversation?.participant(id).map { $0.handle.map { "@\($0)" } ?? $0.name }
        }
    }

    /// Publishes `dm.typing` at most once every 3 s while I type.
    func userTyped() {
        guard throttle.shouldPublish() else { return }
        let session = session
        let id = id
        Task { await session.publishTyping(in: id) }
    }

    /// Polling fallback while the socket is down and the app is frontmost: every 10 s, doubling
    /// to 60 s while nothing new arrives (SPECIFICATION.md 3.3).
    func pollWhileDisconnected() async {
        var interval: TimeInterval = 10
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled else { return }
            guard session.realtimeState != .connected, NSApplication.shared.isActive else {
                interval = 10
                continue
            }
            let before = messages.last?.id
            await catchUp()
            interval = messages.last?.id == before ? min(interval * 2, 60) : 10
        }
    }

    // MARK: Read state

    /// Marks read up to the newest message on screen when it's newer than my marker.
    func markRead() async {
        guard let newest = messages.last?.id, let conversation, !conversation.left else { return }
        let mine = conversation.participant(me)?.lastReadMessageID ?? ""
        guard newest > mine || conversation.unread > 0 else { return }
        do {
            try await session.directMessages.markRead(id, upTo: newest)
            var updated = conversation
            updated.applyRead(userID: me, lastReadMessageID: newest)
            updated.unread = 0
            setConversation(updated)
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// My latest message, for **Seen**.
    var lastOwnMessage: DMMessage? { messages.last { $0.senderID == me && !$0.deleted } }

    var isLastOwnMessageSeen: Bool {
        guard let message = lastOwnMessage, let conversation else { return false }
        return conversation.isSeen(message.id)
    }

    func message(_ id: String?) -> DMMessage? {
        guard let id else { return nil }
        return messages.first { $0.id == id }
    }

    func name(of userID: String) -> String {
        userID == me ? "You" : (conversation?.participant(userID)?.name ?? "Someone")
    }

    // MARK: Actions

    /// Sends; a retry of the same text and reply reuses the idempotency key.
    func send(_ text: String, mediaIDs: [String] = []) async -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !mediaIDs.isEmpty, body.count <= DMLimits.length, !isSending else { return false }
        var request = DMSendRequest(body: body, replyToID: replyingTo?.id)
        request.mediaIDs = mediaIDs
        if let pendingSend, pendingSend.body == request.body, pendingSend.replyToID == request.replyToID {
            request = pendingSend
        }
        pendingSend = request
        isSending = true
        defer { isSending = false }
        do {
            let sent = try await session.directMessages.send(request, in: id)
            pendingSend = nil
            replyingTo = nil
            merge([sent])
            throttle.reset()
            error = nil
            if var conversation {
                conversation.applyRead(userID: me, lastReadMessageID: sent.id)
                setConversation(conversation)
            }
            return true
        } catch {
            self.error = ILError.from(error)
            return false
        }
    }

    func edit(_ message: DMMessage, body: String) async throws {
        let edited = try await session.directMessages.edit(message.id, body: body.trimmingCharacters(in: .whitespacesAndNewlines))
        merge([edited])
    }

    func deleteForMe(_ message: DMMessage) async {
        do {
            try await session.directMessages.deleteForMe(message.id)
            messages.removeAll { $0.id == message.id }
            if replyingTo?.id == message.id { replyingTo = nil }
        } catch {
            self.error = ILError.from(error)
        }
    }

    /// Toggles my reaction, applied at once and replaced by the server's copy.
    func toggleReaction(_ emoji: String, on message: DMMessage) async {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let adding = !(messages[index].reactions.first { $0.emoji == emoji }?.mine ?? false)
        let original = messages[index]
        messages[index].toggleReaction(emoji)
        do {
            merge([try await session.directMessages.setReaction(emoji, on: message.id, adding)])
        } catch {
            merge([original])
            self.error = ILError.from(error)
        }
    }

    func rename(_ title: String) async throws {
        setConversation(try await session.directMessages.rename(id, title: title))
    }

    func toggleMute() async {
        guard let conversation else { return }
        do {
            setConversation(try await session.directMessages.setMuted(id, !conversation.isMuted()))
        } catch {
            self.error = ILError.from(error)
        }
    }

    func leave() async throws {
        try await session.directMessages.leave(id)
    }

    func report(_ reason: DMReportReason, detail: String) async throws {
        try await session.directMessages.report(id, reason: reason, detail: detail)
    }
}
