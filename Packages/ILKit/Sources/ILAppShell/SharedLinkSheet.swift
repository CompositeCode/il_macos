import ILCore
import ILDesign
import SwiftUI

/// Opens a share link (`/s/{token}`) or an email invite (`/invites/{token}`) in the app (SPECIFICATION.md 7.8, 4.4).
struct SharedLinkSheet: View {
    enum Kind { case link(String), invite(String) }
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let kind: Kind
    let open: (String) -> Void
    @State private var target: SharedLinkTarget?
    @State private var password = ""
    @State private var needsPassword = false
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch kind {
            case .link:
                Text("Shared with you").font(.headline)
                if let target {
                    Text(target.title).font(.title3.weight(.semibold))
                    Text("\(target.resourceType.capitalized) · you can \(target.role == "viewer" ? "view" : target.role == "commenter" ? "comment" : "edit")")
                        .foregroundStyle(.secondary)
                } else if needsPassword {
                    SecureField("Password", text: $password).accessibilityIdentifier("share-link-password")
                } else {
                    ProgressView()
                }
            case .invite:
                Text("You've been invited").font(.headline)
                Text("Accept the invitation to add it to Shared with me. Your verified email must match the invitation.")
                    .foregroundStyle(.secondary)
            }
            if let error = action.error, !needsPassword || target != nil { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                switch kind {
                case .link(let token):
                    if target == nil && needsPassword {
                        Button("Unlock") { Task { await resolve(token) } }.keyboardShortcut(.defaultAction).disabled(password.isEmpty)
                    } else if let target {
                        Button("Open") { open(target.route); dismiss() }
                        Button("Add to My Account") {
                            Task { await action.run { _ = try await session.sharing.claimLink(token: token, password: password.isEmpty ? nil : password); open(target.route); dismiss() } }
                        }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("share-link-claim")
                    }
                case .invite(let token):
                    Button("Accept Invitation") {
                        Task { await action.run { let route = try await session.sharing.acceptInvite(token: token); open(route); dismiss() } }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(16)
        .frame(width: 420)
        .task { if case .link(let token) = kind { await resolve(token) } }
    }

    private func resolve(_ token: String) async {
        await action.run {
            do {
                target = try await session.sharing.resolveLink(token: token, password: password.isEmpty ? nil : password)
                needsPassword = false
            } catch let error as ILError where error.code == "share_password_required" || error.code == "share_password_invalid" {
                needsPassword = true
                if !password.isEmpty { throw error }
            }
        }
    }
}
