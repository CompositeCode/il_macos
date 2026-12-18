import AppKit
import ILCore
import SwiftUI

/// The share sheet (SPECIFICATION.md 7.8), shared by documents, lists and their folders:
/// visibility, people and organizations, email invites, share links and watching.
public struct ShareSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let kind: ShareResourceKind
    let resourceID: String
    let title: String
    let watching: Bool?
    let onChange: () -> Void

    @State private var access: ShareAccess?
    @State private var action = ActionState()
    @State private var handle = ""
    @State private var role: ShareRole = .viewer
    @State private var email = ""
    @State private var orgRole: ShareRole = .viewer
    @State private var orgID = ""
    @State private var linkRole: ShareRole = .viewer
    @State private var linkExpiry: LinkExpiry = .never
    @State private var linkPassword = ""
    @State private var newLink: ShareLinkItem?
    @State private var isWatching = false
    @State private var copied = false

    /// - Parameters:
    ///   - watching: the current watch state; `nil` hides the Watch toggle.
    ///   - onChange: called after visibility or watch changes, so the caller can refresh.
    public init(kind: ShareResourceKind, id: String, title: String, watching: Bool? = nil, onChange: @escaping () -> Void = {}) {
        self.kind = kind
        self.resourceID = id
        self.title = title
        self.watching = watching
        self.onChange = onChange
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Share “\(title)”").font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("share-done")
            }
            .padding()
            Divider()
            if let error = action.error {
                ErrorBanner(error) { Task { await reload() } }.padding(.horizontal).padding(.top, 8)
            }
            if let access {
                Form { content(access) }
                    .formStyle(.grouped)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 640)
        .task {
            isWatching = watching ?? false
            orgID = session.organizations.first?.id ?? ""
            await reload()
        }
        .accessibilityIdentifier("share-sheet")
    }

    @ViewBuilder
    private func content(_ access: ShareAccess) -> some View {
        if kind.hasVisibility && access.canManage {
            Section("Visibility") {
                Picker("Who can see this", selection: Binding(get: { access.visibility }, set: { value in
                    Task { await run { try await session.sharing.setVisibility(kind, resourceID, visibility: value, orgID: session.organizations.first?.id); onChange() } }
                })) {
                    Text("Private").tag("private")
                    Text("Anyone with the link").tag("link")
                    if !session.organizations.isEmpty || access.visibility == "org" { Text("Organization members").tag("org") }
                    Text("Public").tag("public")
                }
                .accessibilityIdentifier("share-visibility")
                if access.visibility == "public" {
                    Text("Public \(kind.noun)s can be found by anyone and appear on your profile.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        Section("People") {
            ForEach(access.grants) { grant in
                grantRow(grant, access: access)
            }
            ForEach(access.invites) { invite in
                HStack {
                    Image(systemName: "envelope")
                    VStack(alignment: .leading) {
                        Text(invite.email)
                        Text("Invited · \(invite.role.title)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if access.canManage {
                        Button("Revoke") { Task { await run { try await session.sharing.revokeInvite(kind, resourceID, inviteID: invite.id) } } }
                            .accessibilityIdentifier("share-revoke-invite-\(invite.email)")
                    }
                }
            }
            if access.grants.isEmpty && access.invites.isEmpty {
                Text("Not shared with anyone yet.").foregroundStyle(.secondary)
            }
            if access.canManage {
                HStack {
                    TextField("Handle", text: $handle, prompt: Text("@handle"))
                        .accessibilityIdentifier("share-handle")
                    rolePicker($role, roles: access.assignableRoles, id: "share-role")
                    Button("Share") {
                        Task {
                            await run {
                                _ = try await session.sharing.grant(kind, resourceID, handle: handle, role: role)
                                handle = ""
                            }
                        }
                    }
                    .disabled(handle.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("share-add-person")
                }
                HStack {
                    TextField("Email", text: $email, prompt: Text("name@example.com"))
                        .accessibilityIdentifier("share-email")
                    rolePicker($role, roles: access.assignableRoles, id: "share-email-role")
                    Button("Invite") {
                        Task {
                            await run {
                                _ = try await session.sharing.invite(kind, resourceID, email: email, role: role)
                                email = ""
                            }
                        }
                    }
                    .disabled(!email.contains("@"))
                    .accessibilityIdentifier("share-invite")
                }
                if !session.organizations.isEmpty {
                    HStack {
                        Picker("Organization", selection: $orgID) {
                            ForEach(session.organizations, id: \.id) { org in Text("All members of \(org.name)").tag(org.id) }
                        }
                        .accessibilityIdentifier("share-org")
                        rolePicker($orgRole, roles: access.assignableRoles, id: "share-org-role")
                        Button("Share") {
                            Task { await run { _ = try await session.sharing.grant(kind, resourceID, orgID: orgID, role: orgRole) } }
                        }
                        .disabled(orgID.isEmpty)
                        .accessibilityIdentifier("share-add-org")
                    }
                }
            } else if access.grants.contains(where: { $0.principalID == session.me.id && $0.inheritedFrom == nil }) {
                Button("Leave", role: .destructive) {
                    Task {
                        await run { try await session.sharing.leave(kind, resourceID, userID: session.me.id) }
                        if action.error == nil { onChange(); dismiss() }
                    }
                }
                .accessibilityIdentifier("share-leave")
            }
        }

        if access.canManage {
            Section("Links") {
                ForEach(access.links) { link in
                    HStack {
                        Image(systemName: link.hasPassword ? "lock" : "link")
                        VStack(alignment: .leading) {
                            Text("\(link.role.title) link")
                            Text(link.expiresAt.map { "Expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never expires")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Revoke", role: .destructive) {
                            Task { await run { try await session.sharing.revokeLink(kind, resourceID, linkID: link.id) } }
                        }
                        .accessibilityIdentifier("share-revoke-link")
                    }
                }
                if let newLink, let url = newLink.shareURL {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Copy this link now. For your security it won't be shown again.")
                            .font(.callout).foregroundStyle(.orange)
                        HStack {
                            Text(url).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                                .accessibilityIdentifier("share-new-link")
                            Spacer()
                            Button(copied ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url, forType: .string)
                                copied = true
                            }
                            .accessibilityIdentifier("share-copy-link")
                        }
                    }
                }
                HStack {
                    rolePicker($linkRole, roles: access.assignableRoles.filter { $0 != .manager }, id: "share-link-role")
                    Picker("Expires", selection: $linkExpiry) {
                        ForEach(LinkExpiry.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("share-link-expiry")
                }
                HStack {
                    SecureField("Password (optional)", text: $linkPassword)
                        .accessibilityIdentifier("share-link-password")
                    Button("Create Link") {
                        Task {
                            await run {
                                newLink = try await session.sharing.createLink(kind, resourceID, role: linkRole, expiry: linkExpiry,
                                                                               password: linkPassword.isEmpty ? nil : linkPassword)
                                linkPassword = ""
                                copied = false
                            }
                        }
                    }
                    .accessibilityIdentifier("share-create-link")
                }
            }
        }

        if watching != nil {
            Section("Notifications") {
                Toggle("Watch this \(kind.noun)", isOn: Binding(get: { isWatching }, set: { value in
                    Task {
                        await run {
                            if value { try await session.sharing.watch(kind, resourceID) } else { try await session.sharing.unwatch(kind, resourceID) }
                            isWatching = value
                            onChange()
                        }
                    }
                }))
                .accessibilityIdentifier("share-watch")
            }
        }
    }

    private func grantRow(_ grant: ShareGrantItem, access: ShareAccess) -> some View {
        HStack {
            if grant.isOrg {
                Image(systemName: "building.2").frame(width: 24)
            } else {
                AvatarView(name: grant.displayName, size: 24)
            }
            VStack(alignment: .leading) {
                Text(grant.title)
                if let handle = grant.handle { Text("@\(handle)").font(.caption).foregroundStyle(.secondary) }
                if grant.inheritedFrom != nil { Text("From the folder").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if access.canManage && grant.inheritedFrom == nil {
                Picker("Role", selection: Binding(get: { grant.role }, set: { value in
                    Task { await run { _ = try await session.sharing.changeRole(kind, resourceID, grantID: grant.id, role: value) } }
                })) {
                    ForEach(Array(Set(access.assignableRoles + [grant.role])).sorted()) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("share-grant-role-\(grant.handle ?? grant.displayName)")
                Button {
                    Task { await run { try await session.sharing.revoke(kind, resourceID, grantID: grant.id) } }
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove access")
                .accessibilityLabel("Remove \(grant.title)")
                .accessibilityIdentifier("share-revoke-\(grant.handle ?? grant.displayName)")
            } else {
                Text(grant.role.title).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("share-grant-\(grant.handle ?? grant.displayName)")
    }

    private func rolePicker(_ selection: Binding<ShareRole>, roles: [ShareRole], id: String) -> some View {
        Picker("Role", selection: selection) {
            ForEach(roles) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier(id)
    }

    private func run(_ work: @MainActor () async throws -> Void) async {
        await action.run(work)
        await reload(keepError: true)
    }

    private func reload(keepError: Bool = false) async {
        do {
            access = try await session.sharing.access(kind, resourceID)
            if !keepError { action.error = nil }
            if let access, !access.assignableRoles.contains(role) { role = access.assignableRoles.first ?? .viewer }
        } catch {
            action.error = ILError.from(error)
        }
    }
}
