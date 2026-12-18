import ILAuthFeature
import ILDirectMessagesFeature
import ILDocumentsFeature
import ILListsFeature
import ILCore
import ILDesign
import ILMessagesFeature
import ILNotificationsFeature
import ILOrganizationsFeature
import ILPeopleFeature
import ILSettingsFeature
import SwiftUI

/// The main window: sign-in, the terms and handle gates, then the app (SPECIFICATION.md 4–5).
public struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var addingAccount = false

    public init() {}

    public var body: some View {
        let accounts = app.accounts
        Group {
            if accounts.isRestoring {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = accounts.active, !addingAccount {
                if let reason = session.endedReason {
                    SessionEndedView(reason: reason) { Task { await accounts.endRevokedSession(session) } }
                } else if session.needsTermsAcceptance {
                    TermsGateView(session: session)
                } else if session.needsHandle {
                    HandleClaimView(session: session)
                } else {
                    MainView(addAccount: { addingAccount = true })
                        .environment(session)
                        .id(session.id)
                }
            } else {
                SignInFlow(onCancel: addingAccount ? { addingAccount = false } : nil)
                    .onChange(of: accounts.active?.id) { _, _ in addingAccount = false }
            }
        }
        .environment(accounts)
        .frame(minWidth: 820, minHeight: 560)
        .task { await accounts.restore() }
        .overlay(alignment: .bottom) {
            if app.isMock {
                Text("Mock API").font(.caption2).padding(4).background(.yellow.opacity(0.6), in: Capsule()).padding(6)
                    .accessibilityIdentifier("mock-api-badge")
            }
        }
    }
}

struct SessionEndedView: View {
    let reason: String
    let signIn: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").font(.largeTitle)
            Text(message).multilineTextAlignment(.center)
            Button("Sign In Again", action: signIn).keyboardShortcut(.defaultAction)
        }
        .padding(40)
        .accessibilityIdentifier("session-ended")
    }

    private var message: String {
        switch reason {
        case "lapsed": "Your access has lapsed."
        case "suspended": "Your account is suspended."
        case "banned": "This account has been closed."
        default: "You were signed out of this account."
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(AccountManager.self) private var accounts
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    let addAccount: () -> Void
    @State private var badge = NotificationBadge()
    @State private var dmBadge = DMUnreadBadge()
    @State private var threadStack: [String] = []

    var body: some View {
        @Bindable var router = app.router
        NavigationSplitView {
            Sidebar(badge: badge, dmBadge: dmBadge, addAccount: addAccount)
        } detail: {
            NavigationStack(path: $threadStack) {
                detail(router.selection ?? .home)
                    .navigationDestination(for: String.self) { id in
                        ThreadScreen(messageID: id, navigation: navigation)
                    }
            }
        }
        .task {
            await badge.attach(session)
            await dmBadge.attach(session)
            LocalBanners.shared.attach(session) { route in app.router.open(route: route) }
        }
        .onChange(of: router.openMessageID) { _, id in
            if let id {
                threadStack.append(id)
                router.openMessageID = nil
            }
        }
        .onChange(of: router.selection) { _, _ in threadStack = [] }
        .onChange(of: router.openDocumentID) { _, id in
            if let id { openWindow(id: "document", value: id); router.openDocumentID = nil }
        }
        .onChange(of: router.openListID) { _, id in
            if let id { openWindow(id: "list", value: id); router.openListID = nil }
        }
        .onChange(of: router.webFallback) { _, url in
            if let url { openURL(url); router.webFallback = nil }
        }
        .onChange(of: badge.unread + dmBadge.unread) { _, count in
            // Dock badge: unread notifications plus unread DMs (the push badge rule, #543).
            NSApplication.shared.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        }
        .safeAreaInset(edge: .top) { banners }
        .sheet(isPresented: Binding(get: { app.router.pendingShareToken != nil }, set: { if !$0 { app.router.pendingShareToken = nil } })) {
            if let pending = app.router.pendingShareToken {
                SharedLinkSheet(kind: pending.isInvite ? .invite(pending.token) : .link(pending.token)) { app.router.open(route: $0) }
            }
        }
        .sheet(isPresented: Binding(get: { app.router.openLinkRequested }, set: { app.router.openLinkRequested = $0 })) {
            OpenLinkSheet { app.router.open(route: $0) }
        }
    }

    @ViewBuilder private var banners: some View {
        if session.me.standing.rawValue != "active" {
            Label("Your account is \(session.me.standing.rawValue). Some actions are unavailable.", systemImage: "exclamationmark.octagon")
                .frame(maxWidth: .infinity).padding(8).background(.red.opacity(0.15))
        }
        if case .disconnected = session.realtimeState, !accounts.environment.isMock {
            Label("Reconnecting… live updates are paused.", systemImage: "wifi.exclamationmark")
                .font(.caption).frame(maxWidth: .infinity).padding(4).background(.yellow.opacity(0.15))
                .accessibilityIdentifier("realtime-banner")
        }
    }

    var navigation: MessageNavigation {
        MessageNavigation(
            openThread: { id in threadStack.append(id) },
            openProfile: { handle in app.router.selection = .profile(handle) },
            openTag: { tag in app.router.selection = .tag(tag) }
        )
    }

    @ViewBuilder func detail(_ item: SidebarItem) -> some View {
        switch item {
        case .home: TimelineScreen(navigation: navigation)
        case .drafts: SavedMessagesScreen(kind: .drafts, navigation: navigation)
        case .scheduled: SavedMessagesScreen(kind: .scheduled, navigation: navigation)
        case .bookmarks: SavedMessagesScreen(kind: .bookmarks, navigation: navigation)
        case .explore: ExploreScreen(openProfile: { app.router.selection = .profile($0) })
        case .followRequests: FollowRequestsScreen(openProfile: { app.router.selection = .profile($0) })
        case .notifications: InboxScreen(badge: badge) { route in app.router.open(route: route) }
        case .lists:
            ListsScreen(openList: { app.router.openListID = $0 })
        case .documents:
            DocumentsScreen(openDocument: { app.router.openDocumentID = $0 })
        case .organizations:
            OrganizationsScreen(openRoute: { app.router.open(route: $0) }) { org in
                OrgFeedList(org: org, navigation: navigation)
            }
        case .blog(let mine): BlogScreen(mine: mine) { app.router.open(route: $0) }.id(mine)
        case .directMessages(let userID):
            DirectMessagesScreen(openProfile: { app.router.selection = .profile($0) }, badge: dmBadge, startConversationWith: userID)
                .id(userID ?? "inbox")
        case .tag(let tag): TagScreen(tag: tag, navigation: navigation)
        case .search(let query): SearchScreen(initialQuery: query, navigation: navigation)
        case .profile(let handle):
            ProfileScreen(handle: handle, openProfile: { app.router.selection = .profile($0) }, openSettings: { openSettings() },
                          message: { app.router.selection = .directMessages(startWith: $0.id) }) { person, tab in
                ProfilePostsList(person: person, kind: tab, navigation: navigation)
            }
        }
    }
}

/// An organization's feed with a composer that posts to it.
struct OrgFeedList: View {
    @Environment(Session.self) private var session
    let org: OrgItem
    let navigation: MessageNavigation
    @State private var model: MessageListModel?
    @State private var composing = false

    var body: some View {
        Group {
            if let model {
                MessageListView(model: model, navigation: navigation, emptyTitle: "No posts yet", emptyImage: "building.2", header: {
                    Button("Post to \(org.name)…") { composing = true }.accessibilityIdentifier("org-compose")
                })
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $composing) {
            ComposerView(mode: .post, defaultOrgID: org.id) { posted in model?.insertAtTop(posted) }
        }
        .task {
            let orgs = session.orgs
            let id = org.id
            let model = MessageListModel { cursor in try await orgs.feed(id, cursor: cursor) }
            self.model = model
            await model.reload()
        }
    }
}

/// A person's posts, replies or digs, using the shared message list.
struct ProfilePostsList: View {
    @Environment(Session.self) private var session
    let person: PersonItem
    let kind: String
    let navigation: MessageNavigation
    @State private var model: MessageListModel?

    var body: some View {
        Group {
            if let model {
                MessageListView(model: model, navigation: navigation, emptyTitle: "Nothing here yet", emptyImage: "text.bubble")
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .task {
            let messages = session.messages
            let id = person.id
            let kind = kind
            let model = MessageListModel { cursor in try await messages.userMessages(id, kind: kind, cursor: cursor) }
            self.model = model
            await model.reload()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(AccountManager.self) private var accounts
    @Environment(Session.self) private var session
    let badge: NotificationBadge
    let dmBadge: DMUnreadBadge
    let addAccount: () -> Void
    @State private var followRequests = 0

    var body: some View {
        @Bindable var router = app.router
        List(selection: $router.selection) {
            Section("Messages") {
                Label("Home", systemImage: "house").tag(SidebarItem.home).accessibilityIdentifier("sidebar-home")
                Label("Drafts", systemImage: "doc.text").tag(SidebarItem.drafts).accessibilityIdentifier("sidebar-drafts")
                Label("Scheduled", systemImage: "clock").tag(SidebarItem.scheduled).accessibilityIdentifier("sidebar-scheduled")
                Label("Bookmarks", systemImage: "bookmark").tag(SidebarItem.bookmarks).accessibilityIdentifier("sidebar-bookmarks")
            }
            Section("People") {
                Label("Explore", systemImage: "sparkle.magnifyingglass").tag(SidebarItem.explore).accessibilityIdentifier("sidebar-explore")
                Label("My Profile", systemImage: "person.crop.circle").tag(SidebarItem.profile(session.handle))
                    .accessibilityIdentifier("sidebar-profile")
                Label("Follow Requests", systemImage: "person.badge.clock").tag(SidebarItem.followRequests)
                    .badge(followRequests)
                    .accessibilityIdentifier("sidebar-follow-requests")
                Label("Search", systemImage: "magnifyingglass").tag(SidebarItem.search(""))
                    .accessibilityIdentifier("sidebar-search")
            }
            Section("Direct Messages") {
                Label("Messages", systemImage: "bubble.left.and.bubble.right").tag(SidebarItem.directMessages(startWith: nil))
                    .badge(dmBadge.unread)
                    .accessibilityIdentifier("sidebar-messages-dm")
            }
            Section("Documents and Lists") {
                Label("Documents", systemImage: "doc.richtext").tag(SidebarItem.documents)
                    .accessibilityIdentifier("sidebar-documents")
                Label("Lists", systemImage: "tablecells").tag(SidebarItem.lists)
                    .accessibilityIdentifier("sidebar-lists")
            }
            // Drop messages, rows or lists on a recent list or document to Send to… there (SPECIFICATION.md 12).
            RecentSendTargetsSection(openList: { router.openListID = $0 }, openDocument: { router.openDocumentID = $0 })
            Section("Organizations") {
                Label("Organizations", systemImage: "building.2").tag(SidebarItem.organizations)
                    .accessibilityIdentifier("sidebar-organizations")
            }
            Section("Blog") {
                Label("InterlinedList Blog", systemImage: "newspaper").tag(SidebarItem.blog(mine: false)).accessibilityIdentifier("sidebar-blog")
                Label("My Blog", systemImage: "text.book.closed").tag(SidebarItem.blog(mine: true)).accessibilityIdentifier("sidebar-my-blog")
            }
            Section {
                Label("Notifications", systemImage: "bell").tag(SidebarItem.notifications)
                    .badge(badge.unread)
                    .accessibilityIdentifier("sidebar-notifications")
            }
        }
        .sendToDropHost { route in app.router.open(route: route) }
        .safeAreaInset(edge: .top) { accountSwitcher.padding(8) }
        .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        .task(id: router.selection) { followRequests = (try? await session.people.followRequestCount()) ?? 0 }
    }

    private var accountSwitcher: some View {
        Menu {
            ForEach(accounts.accounts) { account in
                Button {
                    Task { await accounts.switchTo(accountID: account.id) }
                } label: {
                    if account.id == session.id { Label("\(account.displayName) @\(account.handle)", systemImage: "checkmark") }
                    else { Text("\(account.displayName) @\(account.handle)") }
                }
            }
            Divider()
            Button("Add Account…", action: addAccount).disabled(!accounts.canAddAccount)
            Button("Sign Out @\(session.handle)") { Task { await accounts.signOut(accountID: session.id) } }
                .accessibilityIdentifier("sign-out")
            Button("Sign Out of All Devices") { Task { await accounts.signOut(accountID: session.id, everywhere: true) } }
        } label: {
            HStack {
                AvatarView(name: session.me.displayName, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(session.me.displayName).font(.callout.weight(.semibold))
                    Text("@\(session.handle)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .accessibilityIdentifier("account-switcher")
    }
}

/// File ▸ Open Link…: paste any InterlinedList link (SPECIFICATION.md 4.4).
struct OpenLinkSheet: View {
    @Environment(\.dismiss) private var dismiss
    let open: (String) -> Void
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open an InterlinedList link").font(.headline)
            TextField("https://interlinedlist.com/@handle/m/…", text: $link).frame(width: 420).accessibilityIdentifier("open-link-field")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open") { open(link.trimmingCharacters(in: .whitespaces)); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(AppRoute.parse(link) == nil)
            }
        }
        .padding(16)
    }
}

/// A document in its own window (SPECIFICATION.md 4.2).
public struct DocumentWindowRoot: View {
    @Environment(AppModel.self) private var app
    let documentID: String

    public init(documentID: String) { self.documentID = documentID }

    public var body: some View {
        if let session = app.accounts.active {
            DocumentWindow(documentID: documentID)
                .environment(session)
                .environment(app.accounts)
                .frame(minWidth: 700, minHeight: 500)
        } else {
            PlaceholderView("Sign in to open this document", systemImage: "doc")
        }
    }
}

/// A list in its own window (SPECIFICATION.md 4.2).
public struct ListWindowRoot: View {
    @Environment(AppModel.self) private var app
    let listID: String

    public init(listID: String) { self.listID = listID }

    public var body: some View {
        if let session = app.accounts.active {
            ListWindow(listID: listID, openList: { app.router.openListID = $0 })
                .environment(session)
                .environment(app.accounts)
                .frame(minWidth: 820, minHeight: 520)
        } else {
            PlaceholderView("Sign in to open this list", systemImage: "tablecells")
        }
    }
}
