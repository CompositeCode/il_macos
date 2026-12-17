import ILCore
import ILDesign
import SwiftUI

/// Follow / Request to follow / Requested / Following, with unfollow and withdraw (SPECIFICATION.md 10.2).
public struct FollowButton: View {
    @Environment(Session.self) private var session
    @Binding var person: PersonItem
    @State private var error: ILError?

    public init(person: Binding<PersonItem>) { _person = person }

    private var title: String {
        if person.isFollowing { return "Following" }
        if person.isRequested { return "Requested" }
        return person.isPrivate ? "Request to Follow" : "Follow"
    }

    public var body: some View {
        Button(title) { Task { await toggle() } }
            .buttonStyle(.borderedProminent)
            .tint(person.isFollowing || person.isRequested ? .gray : .accentColor)
            .disabled(person.id == session.id || !session.can(\.follow))
            .help(person.isFollowing ? "Unfollow" : (person.isRequested ? "Withdraw request" : title))
            .accessibilityIdentifier("follow-button")
            .accessibilityValue(person.viewer?.following ?? "none")
    }

    private func toggle() async {
        let original = person
        do {
            if person.isFollowing || person.isRequested {
                person.viewer?.following = "none"
                if original.isFollowing { person.counts.followers -= 1 }
                try await session.people.unfollow(person.id)
            } else {
                let status = try await session.people.follow(person.id)
                person.viewer?.following = status
                if status == "accepted" { person.counts.followers += 1 }
            }
        } catch {
            person = original
            self.error = ILError.from(error)
        }
    }
}

/// A person's profile with their tabs (SPECIFICATION.md 10.1). The posts list is supplied by the
/// app shell so this module doesn't depend on the Messages feature.
public struct ProfileScreen<Posts: View>: View {
    @Environment(Session.self) private var session
    let handle: String
    let posts: (PersonItem, String) -> Posts
    let openProfile: (String) -> Void
    let openSettings: () -> Void
    let message: ((PersonItem) -> Void)?
    @State private var person: PersonItem?
    @State private var tab = "posts"
    @State private var people: [PersonItem] = []
    @State private var error: ILError?
    @State private var reporting = false
    @State private var confirmBlock = false

    public init(handle: String, openProfile: @escaping (String) -> Void, openSettings: @escaping () -> Void,
                message: ((PersonItem) -> Void)? = nil,
                @ViewBuilder posts: @escaping (PersonItem, String) -> Posts) {
        self.handle = handle
        self.message = message
        self.posts = posts
        self.openProfile = openProfile
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let error { ErrorBanner(error) { Task { await load() } }.padding() }
            if let person {
                header(person)
                Picker("Profile tab", selection: $tab) {
                    Text("Posts").tag("posts")
                    Text("Replies").tag("replies")
                    Text("Dug").tag("dug")
                    Text("Followers").tag("followers")
                    Text("Following").tag("following")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .accessibilityIdentifier("profile-tabs")
                Divider().padding(.top, 8)
                if person.redacted {
                    PlaceholderView("This account is private", systemImage: "lock",
                                    message: "Only approved followers see their bio and posts.")
                } else if tab == "followers" || tab == "following" {
                    List(people) { other in
                        PersonRow(person: other) { openProfile(other.handle) }
                    }
                    .task(id: tab) { await loadPeople(person) }
                } else {
                    posts(person, tab).id("\(person.id)-\(tab)")
                }
            } else if error == nil {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .navigationTitle(person.map { "@\($0.handle)" } ?? "@\(handle)")
        .task(id: handle) { await load() }
        .sheet(isPresented: $reporting) {
            if let person {
                ReportSheetLite(title: "Report @\(person.handle)") { reason, detail in
                    try await session.people.report(person.id, reason: reason, detail: detail)
                }
            }
        }
        .confirmationDialog("Block @\(person?.handle ?? "")?", isPresented: $confirmBlock) {
            Button("Block", role: .destructive) { Task { await setBlock(true) } }
        } message: {
            Text("You won't see each other's profiles, posts or threads, or be able to message each other. Follows between you are removed, and unblocking doesn't restore them. They aren't notified.")
        }
    }

    private func header(_ person: PersonItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                AvatarView(name: person.displayName, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(person.displayName).font(.title2.weight(.semibold))
                        if person.isPrivate { Image(systemName: "lock").foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 6) {
                        Text("@\(person.handle)").foregroundStyle(.secondary)
                        if person.viewer?.followedBy == true {
                            Text("Follows you").font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                                .accessibilityIdentifier("follows-you")
                        }
                    }
                    if let pronouns = person.pronouns { Text(pronouns).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if person.id == session.id {
                    Button("Edit Profile", action: openSettings).accessibilityIdentifier("edit-profile")
                } else {
                    if let message {
                        Button("Message") { message(person) }
                            .disabled(!session.can(\.sendDm))
                            .accessibilityIdentifier("profile-message")
                    }
                    FollowButton(person: Binding(get: { self.person ?? person }, set: { self.person = $0 }))
                    moreMenu(person)
                }
            }
            if let bio = person.bio, !bio.isEmpty { MarkdownText(bio) }
            HStack(spacing: 16) {
                if let location = person.location { Label(location, systemImage: "mappin") }
                ForEach(person.links, id: \.self) { link in
                    if let url = URL(string: link) { Link(url.host() ?? link, destination: url) }
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Text("**\(person.counts.messages)** posts")
                Text("**\(person.counts.followers)** followers").accessibilityIdentifier("follower-count")
                Text("**\(person.counts.following)** following")
            }
            .font(.callout)
        }
        .padding()
        .accessibilityIdentifier("profile-header")
    }

    private func moreMenu(_ person: PersonItem) -> some View {
        Menu {
            Button(person.viewer?.muting == true ? "Unmute" : "Mute") { Task { await setMute(!(person.viewer?.muting ?? false)) } }
                .accessibilityIdentifier("mute-toggle")
            Button(person.viewer?.blocking == true ? "Unblock" : "Block…") {
                if person.viewer?.blocking == true { Task { await setBlock(false) } } else { confirmBlock = true }
            }
            Button("Report @\(person.handle)…") { reporting = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("profile-more")
    }

    private func load() async {
        do {
            person = try await session.people.profile(handle)
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    private func loadPeople(_ person: PersonItem) async {
        do {
            people = tab == "followers" ? try await session.people.followers(person.id) : try await session.people.following(person.id)
        } catch {
            self.error = ILError.from(error)
        }
    }

    private func setMute(_ on: Bool) async {
        guard let person else { return }
        do {
            try await session.people.setMute(person.id, on)
            self.person?.viewer?.muting = on
        } catch { self.error = ILError.from(error) }
    }

    private func setBlock(_ on: Bool) async {
        guard let person else { return }
        do {
            try await session.people.setBlock(person.id, on)
            await load()
        } catch { self.error = ILError.from(error) }
    }
}

public struct PersonRow: View {
    let person: PersonItem
    let open: () -> Void

    public init(person: PersonItem, open: @escaping () -> Void) {
        self.person = person
        self.open = open
    }

    public var body: some View {
        HStack(spacing: 10) {
            AvatarView(name: person.displayName, size: 32)
            VStack(alignment: .leading) {
                Text(person.displayName).fontWeight(.medium)
                Text("@\(person.handle)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            FollowButtonInline(person: person)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("person-\(person.handle)")
    }
}

/// Follow button for list rows (keeps its own copy of the person).
struct FollowButtonInline: View {
    @State var person: PersonItem
    var body: some View { FollowButton(person: $person).controlSize(.small) }
}

/// Explore and Who to follow, with people search (SPECIFICATION.md 10.3).
public struct ExploreScreen: View {
    @Environment(Session.self) private var session
    let openProfile: (String) -> Void
    @State private var query = ""
    @State private var suggestions: [PersonItem] = []
    @State private var results: [PersonItem] = []
    @State private var error: ILError?

    public init(openProfile: @escaping (String) -> Void) { self.openProfile = openProfile }

    public var body: some View {
        List {
            if let error { ErrorBanner(error) }
            if query.isEmpty {
                Section("Who to follow") {
                    ForEach(suggestions) { person in PersonRow(person: person) { openProfile(person.handle) } }
                }
            } else {
                Section("People") {
                    ForEach(results) { person in PersonRow(person: person) { openProfile(person.handle) } }
                }
            }
        }
        .searchable(text: $query, prompt: "Search people")
        .navigationTitle("Explore")
        .task { do { suggestions = try await session.people.suggestions() } catch { self.error = ILError.from(error) } }
        .task(id: query) {
            guard !query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do { results = try await session.people.search(query) } catch { self.error = ILError.from(error) }
        }
    }
}

/// Report sheet for people (same reasons as messages).
struct ReportSheetLite: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let submit: (ReportReason, String) async throws -> Void
    @State private var reason: ReportReason = .spam
    @State private var detail = ""
    @State private var sent = false
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if sent {
                Text("Thanks. Moderators review every report. Reporting doesn't block or mute anyone.")
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else {
                Picker("Reason", selection: $reason) { ForEach(ReportReason.allCases) { Text($0.title).tag($0) } }
                TextField("Describe the wider pattern (optional)", text: $detail, axis: .vertical).lineLimit(3...6)
                if let error = action.error { ErrorBanner(error) }
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Report") { Task { await action.run { try await submit(reason, detail); sent = true } } }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

/// Incoming requests with Approve / Reject, outgoing with Withdraw (SPECIFICATION.md 10.2).
public struct FollowRequestsScreen: View {
    @Environment(Session.self) private var session
    let openProfile: (String) -> Void
    @State private var incoming = true
    @State private var people: [PersonItem] = []
    @State private var error: ILError?

    public init(openProfile: @escaping (String) -> Void) { self.openProfile = openProfile }

    public var body: some View {
        List {
            if let error { ErrorBanner(error) }
            ForEach(people) { person in
                HStack {
                    AvatarView(name: person.displayName, size: 30)
                    VStack(alignment: .leading) {
                        Text(person.displayName).fontWeight(.medium)
                        Text("@\(person.handle)").font(.caption).foregroundStyle(.secondary)
                    }
                    .onTapGesture { openProfile(person.handle) }
                    Spacer()
                    if incoming {
                        Button("Approve") { Task { await answer(person, true) } }.accessibilityIdentifier("approve-\(person.handle)")
                        Button("Reject") { Task { await answer(person, false) } }.accessibilityIdentifier("reject-\(person.handle)")
                    } else {
                        Button("Withdraw") { Task { try? await session.people.unfollow(person.id); await load() } }
                    }
                }
            }
        }
        .overlay { if people.isEmpty && error == nil { PlaceholderView(incoming ? "No requests waiting" : "No pending requests", systemImage: "person.badge.clock") } }
        .navigationTitle("Follow Requests")
        .toolbar {
            Picker("Direction", selection: $incoming) {
                Text("Incoming").tag(true)
                Text("Outgoing").tag(false)
            }
            .pickerStyle(.segmented)
        }
        .task(id: incoming) { await load() }
    }

    private func load() async {
        do { people = try await session.people.followRequests(incoming: incoming); error = nil } catch { self.error = ILError.from(error) }
    }

    private func answer(_ person: PersonItem, _ approve: Bool) async {
        do {
            try await session.people.answerFollowRequest(person.id, approve: approve)
            people.removeAll { $0.id == person.id }
        } catch {
            self.error = ILError.from(error)
        }
    }
}
