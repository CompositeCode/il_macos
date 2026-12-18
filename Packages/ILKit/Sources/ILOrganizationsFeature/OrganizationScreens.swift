import ILCore
import ILDesign
import SwiftUI

/// My organizations, pending invitations and New organization (SPECIFICATION.md 10.5).
public struct OrganizationsScreen<Feed: View>: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    let openRoute: (String) -> Void
    let feed: (OrgItem) -> Feed
    @State private var orgs: [OrgItem] = []
    @State private var selected: OrgItem?
    @State private var newName = ""
    @State private var creating = false
    @State private var action = ActionState()

    public init(openRoute: @escaping (String) -> Void, @ViewBuilder feed: @escaping (OrgItem) -> Feed) {
        self.openRoute = openRoute
        self.feed = feed
    }

    public var body: some View {
        HSplitView {
            List(selection: Binding(get: { selected?.id }, set: { id in selected = orgs.first { $0.id == id } })) {
                let invitations = orgs.filter(\.isInvitation)
                if !invitations.isEmpty {
                    Section("Invitations") {
                        ForEach(invitations) { org in
                            HStack {
                                Text(org.name)
                                Spacer()
                                Button("Accept") { Task { await action.run { _ = try await session.orgs.accept(org.id); await load() } } }
                                    .accessibilityIdentifier("org-accept-\(org.name)")
                                Button("Decline") { Task { await action.run { try await session.orgs.remove(org.id, member: session.id); await load() } } }
                            }
                        }
                    }
                }
                Section("Your organizations") {
                    ForEach(orgs.filter { !$0.isInvitation }) { org in
                        VStack(alignment: .leading) {
                            Text(org.name).fontWeight(.medium)
                            Text("\(org.memberCount ?? 0) members · \(org.isAdmin ? "Admin" : "Member")").font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(org.id)
                        .accessibilityIdentifier("org-\(org.name)")
                    }
                }
            }
            .frame(minWidth: 220, idealWidth: 260)
            Group {
                if let selected, !selected.isInvitation {
                    OrganizationDetail(org: selected, openRoute: openRoute, feed: feed) { await load() }.id(selected.id)
                } else {
                    PlaceholderView("Choose an organization", systemImage: "building.2",
                                    message: "Organizations share a feed, lists and documents. They're SubstratalApps Organizations, so they're the same in every SubstratalApps app.")
                }
            }
            .frame(minWidth: 420)
        }
        .navigationTitle("Organizations")
        .toolbar {
            Button { creating = true } label: { Label("New Organization", systemImage: "plus") }
                .accessibilityIdentifier("org-new")
        }
        .alert("New organization", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create Organization") {
                Task { await action.run { let org = try await session.orgs.create(name: newName); newName = ""; await load(); selected = org; await session.reload() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll be its admin. If you signed in through the SubstratalApps sign-in page, manage organizations in SubstratalApps instead.")
        }
        .overlay(alignment: .bottom) { if let error = action.error { ErrorBanner(error).padding() } }
        .task { await load() }
    }

    private func load() async {
        do {
            orgs = try await session.orgs.list()
            if let current = selected { selected = orgs.first { $0.id == current.id } }
        } catch {
            action.error = ILError.from(error)
        }
    }
}

struct OrganizationDetail<Feed: View>: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    let org: OrgItem
    let openRoute: (String) -> Void
    let feed: (OrgItem) -> Feed
    let changed: () async -> Void
    @State private var tab = "feed"
    @State private var members: [OrgMemberItem] = []
    @State private var lists: [(title: String, route: String)] = []
    @State private var documents: [(title: String, route: String)] = []
    @State private var inviteEmail = ""
    @State private var inviteRole = "member"
    @State private var name = ""
    @State private var description = ""
    @State private var confirmLeave = false
    @State private var action = ActionState()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(org.name).font(.title2.weight(.semibold))
                    if let description = org.description { Text(description).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding()
            Picker("Section", selection: $tab) {
                Text("Feed").tag("feed")
                Text("Lists").tag("lists")
                Text("Documents").tag("documents")
                Text("Members").tag("members")
                if org.isAdmin { Text("Settings").tag("settings") }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .accessibilityIdentifier("org-tabs")
            Divider().padding(.top, 8)
            if let error = action.error { ErrorBanner(error).padding() }
            switch tab {
            case "feed": feed(org)
            case "lists": itemList(lists, empty: "No lists shared with this organization")
            case "documents": itemList(documents, empty: "No documents shared with this organization")
            case "members": membersView
            default: settingsView
            }
        }
        .task(id: tab) { await loadTab() }
        .confirmationDialog("Leave \(org.name)?", isPresented: $confirmLeave) {
            Button("Leave Organization", role: .destructive) {
                Task { await action.run { try await session.orgs.remove(org.id, member: session.id); await session.reload(); await changed() } }
            }
        } message: {
            Text("You lose access to its feed, lists and documents straight away. If it pays for your Standard plan, you'll be on Free unless you have your own subscription.")
        }
    }

    private func itemList(_ items: [(title: String, route: String)], empty: String) -> some View {
        List(items, id: \.route) { item in
            Button(item.title) { openRoute(item.route) }.buttonStyle(.link)
        }
        .overlay { if items.isEmpty { PlaceholderView(empty, systemImage: "tray") } }
    }

    private var membersView: some View {
        List {
            ForEach(members) { member in
                HStack {
                    AvatarView(name: member.displayName ?? member.email ?? "?", size: 26)
                    VStack(alignment: .leading) {
                        Text(member.displayName ?? member.email ?? "Invited")
                        Text(member.membershipStatus == "pending" ? "Invitation sent" : (member.handle.map { "@\($0)" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if org.isAdmin && member.userID != session.id {
                        Picker("Role", selection: Binding(get: { member.role }, set: { role in
                            Task { await action.run { try await session.orgs.setRole(org.id, member: member.userID, role: role); await loadTab() } }
                        })) {
                            Text("Member").tag("member")
                            Text("Admin").tag("org_admin")
                        }
                        .labelsHidden().fixedSize()
                        Button("Remove", role: .destructive) {
                            Task { await action.run { try await session.orgs.remove(org.id, member: member.userID); await loadTab() } }
                        }
                    } else {
                        Text(member.role == "org_admin" ? "Admin" : "Member").foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("org-member-\(member.handle ?? member.userID)")
            }
            if org.isAdmin {
                Section("Invite someone") {
                    HStack {
                        TextField("Email address", text: $inviteEmail).accessibilityIdentifier("org-invite-email")
                        Picker("Role", selection: $inviteRole) {
                            Text("Member").tag("member")
                            Text("Admin").tag("org_admin")
                        }
                        .labelsHidden().fixedSize()
                        Button("Invite") {
                            Task { await action.run { try await session.orgs.invite(org.id, email: inviteEmail, role: inviteRole); inviteEmail = ""; await loadTab() } }
                        }
                        .disabled(!inviteEmail.contains("@"))
                        .accessibilityIdentifier("org-invite")
                    }
                }
            }
            Section {
                Button("Leave Organization", role: .destructive) { confirmLeave = true }
            }
        }
    }

    private var settingsView: some View {
        Form {
            TextField("Name", text: $name)
            TextField("Description", text: $description, axis: .vertical)
            Button("Save") { Task { await action.run { _ = try await session.orgs.update(org.id, name: name, description: description); await changed() } } }
            Section("Standard through this organization") {
                Button("Manage in SubstratalApps…") {
                    Task { await action.run { if let url = try await session.orgs.subscriptionManageURL(org.id) { openURL(url) } } }
                }
            }
            Section("LinkedIn pages") {
                Text("Connecting the organization's LinkedIn and assigning pages is done on the website.").foregroundStyle(.secondary)
                Button("Open on the Website") { openURL(URL(string: "https://interlinedlist.com/orgs/\(org.id)/settings")!) }
            }
        }
        .formStyle(.grouped)
        .onAppear { name = org.name; description = org.description ?? "" }
    }

    private func loadTab() async {
        do {
            switch tab {
            case "members": members = try await session.orgs.members(org.id)
            case "lists", "documents":
                let items = try await session.orgs.items(org.id)
                lists = items.lists
                documents = items.documents
            default: break
            }
        } catch {
            action.error = ILError.from(error)
        }
    }
}
