import ILCore
import ILDesign
import SwiftUI

/// Shown before anything else whenever `me.needs_terms_acceptance` is true (SPECIFICATION.md 5.1).
public struct TermsGateView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(\.openURL) private var openURL
    let session: Session
    @State private var agreed = false
    @State private var action = ActionState()

    public init(session: Session) { self.session = session }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Terms of Service").font(.title2.weight(.semibold))
            Text("To keep using InterlinedList, please read and agree to the Terms of Service and EULA (version \(session.me.termsVersion)). They prohibit objectionable content and abusive behaviour.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Read the Terms of Service") { openURL(Terms.termsURL) }
                Button("Read the EULA") { openURL(Terms.eulaURL) }
            }
            Toggle("I agree to the Terms of Service and EULA", isOn: $agreed)
                .accessibilityIdentifier("terms-agree")
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Sign Out") { Task { await accounts.signOut(accountID: session.id) } }
                Spacer()
                Button("Continue") { Task { await action.run { try await accounts.acceptTerms(session) } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!agreed || action.isRunning)
                    .accessibilityIdentifier("terms-continue")
            }
        }
        .padding(32)
        .frame(maxWidth: 480)
        .accessibilityIdentifier("terms-gate")
    }
}

/// Shown when `needs_handle` is true: 3–30 letters, numbers or underscores, checked live.
public struct HandleClaimView: View {
    @Environment(AccountManager.self) private var accounts
    let session: Session
    @State private var handle = ""
    @State private var available: Bool?
    @State private var action = ActionState()

    public init(session: Session) { self.session = session }

    private var valid: Bool { handle.range(of: "^[A-Za-z0-9_]{3,30}$", options: .regularExpression) != nil }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose your handle").font(.title2.weight(.semibold))
            Text("It becomes your address: interlinedlist.com/@\(handle.isEmpty ? "handle" : handle)")
                .foregroundStyle(.secondary)
            HStack {
                Text("@")
                TextField("handle", text: $handle).accessibilityIdentifier("handle-field")
                if valid, let available {
                    Image(systemName: available ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(available ? .green : .red)
                        .accessibilityLabel(available ? "Available" : "Taken")
                        .accessibilityIdentifier(available ? "handle-available" : "handle-taken")
                }
            }
            if !handle.isEmpty && !valid {
                Text("Use 3–30 letters, numbers or underscores.").font(.caption).foregroundStyle(.orange)
            }
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Sign Out") { Task { await accounts.signOut(accountID: session.id) } }
                Spacer()
                Button("Claim Handle") { Task { await action.run { try await accounts.claimHandle(handle, in: session) } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid || available == false || action.isRunning)
                    .accessibilityIdentifier("handle-claim")
            }
        }
        .padding(32)
        .frame(maxWidth: 480)
        .task(id: handle) {
            available = nil
            guard valid else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            available = await accounts.isHandleAvailable(handle, in: session)
        }
    }
}
