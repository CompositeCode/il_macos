import ILCore
import ILDesign
import SwiftUI

/// Navigation the message screens need from the app shell.
public struct MessageNavigation {
    public var openThread: (String) -> Void
    public var openProfile: (String) -> Void
    public var openTag: (String) -> Void

    public init(openThread: @escaping (String) -> Void, openProfile: @escaping (String) -> Void, openTag: @escaping (String) -> Void) {
        self.openThread = openThread
        self.openProfile = openProfile
        self.openTag = openTag
    }
}

/// Sheets a message list can present.
enum MessageSheet: Identifiable {
    case reply(MessageItem), quote(MessageItem), edit(MessageItem), report(MessageItem), history(MessageItem), draft(MessageItem), sendTo(MessageItem)
    var id: String {
        switch self {
        case .reply(let m): "reply-\(m.id)"
        case .quote(let m): "quote-\(m.id)"
        case .edit(let m): "edit-\(m.id)"
        case .report(let m): "report-\(m.id)"
        case .history(let m): "history-\(m.id)"
        case .draft(let m): "draft-\(m.id)"
        case .sendTo(let m): "send-\(m.id)"
        }
    }
}

/// A scrolling list of messages with every row action wired up.
public struct MessageListView<Header: View>: View {
    @Environment(Session.self) private var session
    @Bindable var model: MessageListModel
    let navigation: MessageNavigation
    let emptyTitle: String
    let emptyImage: String
    let header: Header
    var onPosted: (MessageItem) -> Void = { _ in }
    @State private var sheet: MessageSheet?

    public init(model: MessageListModel, navigation: MessageNavigation, emptyTitle: String, emptyImage: String,
                onPosted: @escaping (MessageItem) -> Void = { _ in }, @ViewBuilder header: () -> Header = { EmptyView() }) {
        self.model = model
        self.navigation = navigation
        self.emptyTitle = emptyTitle
        self.emptyImage = emptyImage
        self.onPosted = onPosted
        self.header = header()
    }

    public var body: some View {
        List {
            header
            if let error = model.error {
                ErrorBanner(error) { Task { await model.reload() } }
            }
            ForEach(model.items) { message in
                MessageRow(message, actions: actions)
                    .onAppear { if message.id == model.items.last?.id { Task { await model.loadMore() } } }
            }
            if model.isLoading && model.items.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if !model.isLoading && model.items.isEmpty && model.error == nil {
                PlaceholderView(emptyTitle, systemImage: emptyImage)
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .reply(let m): ComposerView(mode: .reply(m)) { posted in model.update(m.id) { $0.counts.replies += 1 }; onPosted(posted) }
            case .quote(let m): ComposerView(mode: .quote(m)) { onPosted($0) }
            case .draft(let m): ComposerView(mode: .draft(m)) { _ in model.remove(m.id); }
            case .edit(let m): EditMessageSheet(message: m) { model.replace($0) }
            case .report(let m):
                ReportSheet(title: "Report @\(m.author?.handle ?? "")'s message") { reason, detail in
                    try await session.messages.report(m.id, reason: reason, detail: detail)
                }
            case .history(let m): EditHistorySheet(message: m)
            case .sendTo(let m): SendToSheet(source: .messages([m.id]))
            }
        }
    }

    private var actions: MessageRowActions {
        var actions = MessageRowActions(
            openThread: { navigation.openThread($0.id) },
            openProfile: navigation.openProfile,
            openTag: navigation.openTag,
            reply: { sheet = .reply($0) },
            quote: { sheet = .quote($0) },
            edit: { sheet = $0.status == "draft" ? .draft($0) : .edit($0) },
            report: { sheet = .report($0) },
            showHistory: { sheet = .history($0) },
            changed: { model.replace($0) },
            deleted: { model.remove($0) }
        )
        actions.sendTo = { sheet = .sendTo($0) }
        return actions
    }
}

/// Home: Following · Everything · Mine · Followers, with the "new messages" pill (SPECIFICATION.md 6.1).
public struct TimelineScreen: View {
    @Environment(Session.self) private var session
    let navigation: MessageNavigation
    @State private var tab: TimelineTab = .following
    @State private var orgTab = false
    @State private var orgID: String?
    @State private var model: MessageListModel?
    @State private var composing = false
    @State private var listener: UUID?

    public init(navigation: MessageNavigation) { self.navigation = navigation }

    public var body: some View {
        Group {
            if let model {
                MessageListView(model: model, navigation: navigation, emptyTitle: "Nothing here yet", emptyImage: "text.bubble",
                                onPosted: { model.insertAtTop($0) }) {
                    if model.newCount > 0 {
                        Button("\(model.newCount) new message\(model.newCount == 1 ? "" : "s")") { Task { await model.reload() } }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("new-messages-pill")
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack {
                    Picker("Timeline", selection: Binding(get: { orgTab ? "org" : tab.rawValue }, set: { value in
                        if value == "org" { orgTab = true; orgID = orgID ?? session.organizations.first?.id }
                        else { orgTab = false; tab = TimelineTab(rawValue: value) ?? .following }
                    })) {
                        ForEach(TimelineTab.allCases) { Text($0.title).tag($0.rawValue) }
                        if !session.organizations.isEmpty { Text("Org").tag("org") }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("timeline-tabs")
                    if orgTab && session.organizations.count > 1 {
                        Picker("Organization", selection: $orgID) {
                            ForEach(session.organizations, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .fixedSize()
                    }
                }
            }
            ToolbarItem {
                Button { composing = true } label: { Label("New Message", systemImage: "square.and.pencil") }
                    .keyboardShortcut("n", modifiers: .command)
                    .accessibilityIdentifier("new-message")
            }
        }
        .sheet(isPresented: $composing) {
            ComposerView { posted in
                if posted.status == "published" { model?.insertAtTop(posted) }
            }
        }
        .task {
            if let raw = session.settings?.resolved.defaultTimelineTab?.rawValue, let initial = TimelineTab(rawValue: raw) { tab = initial }
            let messages = session.messages
            let model = MessageListModel { [tab] cursor in try await messages.timeline(tab, cursor: cursor) }
            self.model = model
            await model.reload()
            listener = session.hub.listen("timeline.new") { _ in model.newCount += 1 }
        }
        .onChange(of: "\(orgTab ? "org:\(orgID ?? "")" : tab.rawValue)") { _, _ in
            guard let model else { return }
            let messages = session.messages
            let orgs = session.orgs
            if orgTab, let orgID {
                model.replaceLoader { cursor in try await orgs.feed(orgID, cursor: cursor) }
            } else {
                let tab = tab
                model.replaceLoader { cursor in try await messages.timeline(tab, cursor: cursor) }
            }
            Task { await model.reload() }
        }
        .onDisappear { if let listener { session.hub.stopListening(listener) } }
    }
}

/// One message with ancestors and nested replies (depth ≤ 6, then "Continue thread →").
public struct ThreadScreen: View {
    @Environment(Session.self) private var session
    let messageID: String
    let navigation: MessageNavigation
    @State private var ancestors: [MessageItem] = []
    @State private var message: MessageItem?
    @State private var replies: [MessageItem] = []
    @State private var error: ILError?
    @State private var sheet: MessageSheet?

    public init(messageID: String, navigation: MessageNavigation) {
        self.messageID = messageID
        self.navigation = navigation
    }

    public var body: some View {
        List {
            if let error { ErrorBanner(error) { Task { await load() } } }
            ForEach(ancestors) { ancestor in
                MessageRow(ancestor, actions: actions).opacity(0.8)
            }
            if let message {
                MessageRow(message, actions: actions)
                    .padding(.vertical, 4)
                    .background(.tint.opacity(0.06))
                    .accessibilityIdentifier("thread-focus")
            }
            ForEach(replies) { reply in replyTree(reply) }
        }
        .navigationTitle("Thread")
        .task(id: messageID) { await load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .reply(let m): ComposerView(mode: .reply(m)) { _ in Task { await load() } }
            case .quote(let m): ComposerView(mode: .quote(m))
            case .edit(let m): EditMessageSheet(message: m) { _ in Task { await load() } }
            case .report(let m):
                ReportSheet(title: "Report @\(m.author?.handle ?? "")'s message") { reason, detail in
                    try await session.messages.report(m.id, reason: reason, detail: detail)
                }
            case .history(let m): EditHistorySheet(message: m)
            case .sendTo(let m): SendToSheet(source: .thread(m.id))
            case .draft: EmptyView()
            }
        }
    }

    private func replyTree(_ reply: MessageItem) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            MessageRow(reply, actions: actions)
            ForEach(reply.replies) { child in replyTree(child).padding(.leading, 20) }
            if reply.hasMoreReplies {
                Button("Continue thread →") { navigation.openThread(reply.id) }.buttonStyle(.link).padding(.leading, 46)
            }
        })
    }

    private var actions: MessageRowActions {
        MessageRowActions(
            openThread: { navigation.openThread($0.id) },
            openProfile: navigation.openProfile,
            openTag: navigation.openTag,
            reply: { sheet = .reply($0) },
            quote: { sheet = .quote($0) },
            edit: { sheet = .edit($0) },
            report: { sheet = .report($0) },
            showHistory: { sheet = .history($0) },
            changed: { _ in Task { await load() } },
            deleted: { _ in Task { await load() } },
            sendTo: { sheet = .sendTo($0) }
        )
    }

    private func load() async {
        do {
            let thread = try await session.messages.thread(messageID)
            ancestors = thread.ancestors
            message = thread.message
            replies = thread.replies
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }
}

/// Drafts, Scheduled and Bookmarks share the list; drafts open in the composer.
public struct SavedMessagesScreen: View {
    public enum Kind { case drafts, scheduled, bookmarks }
    @Environment(Session.self) private var session
    let kind: Kind
    let navigation: MessageNavigation
    @State private var model: MessageListModel?

    public init(kind: Kind, navigation: MessageNavigation) {
        self.kind = kind
        self.navigation = navigation
    }

    private var title: String {
        switch kind {
        case .drafts: "Drafts"
        case .scheduled: "Scheduled"
        case .bookmarks: "Bookmarks"
        }
    }

    public var body: some View {
        Group {
            if let model {
                MessageListView(model: model, navigation: navigation, emptyTitle: "No \(title.lowercased())",
                                emptyImage: kind == .bookmarks ? "bookmark" : (kind == .drafts ? "doc.text" : "clock"))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .task(id: title) {
            let messages = session.messages
            let kind = kind
            let model = MessageListModel { cursor in
                switch kind {
                case .drafts: try await messages.drafts(cursor: cursor)
                case .scheduled: try await messages.scheduled(cursor: cursor)
                case .bookmarks: try await messages.bookmarks(cursor: cursor)
                }
            }
            self.model = model
            await model.reload()
        }
    }
}

/// A hashtag's public messages with Follow / Unfollow.
public struct TagScreen: View {
    @Environment(Session.self) private var session
    let tag: String
    let navigation: MessageNavigation
    @State private var model: MessageListModel?
    @State private var following = false
    @State private var sendingTag = false

    public init(tag: String, navigation: MessageNavigation) {
        self.tag = tag
        self.navigation = navigation
    }

    public var body: some View {
        Group {
            if let model {
                MessageListView(model: model, navigation: navigation, emptyTitle: "No messages with #\(tag)", emptyImage: "number")
            } else {
                ProgressView()
            }
        }
        .navigationTitle("#\(tag)")
        .sheet(isPresented: $sendingTag) { SendToSheet(source: .tag(tag)) }
        .toolbar {
            Button("Send to…") { sendingTag = true }.accessibilityIdentifier("tag-send-to")
            Button(following ? "Following" : "Follow") {
                Task {
                    let next = !following
                    try? await session.messages.setTagFollow(tag, next)
                    following = next
                }
            }
            .accessibilityIdentifier("tag-follow")
        }
        .task(id: tag) {
            let messages = session.messages
            let tag = tag
            let model = MessageListModel { cursor in try await messages.tagMessages(tag, cursor: cursor) }
            self.model = model
            following = (try? await messages.followedTags().contains(tag.lowercased())) ?? false
            await model.reload()
        }
    }
}
