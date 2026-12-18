import ILCore
import ILDesign
import SwiftUI

/// UI tests pass `-ILUITesting` so system AutoFill (password suggestions, Save Password) doesn't cover the
/// window and swallow the next click.
private let isUITesting = ProcessInfo.processInfo.arguments.contains("-ILUITesting")

/// The welcome window's flow: sign in → two-factor, or sign up, or reset a password (SPECIFICATION.md 5.1).
public struct SignInFlow: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(\.openURL) private var openURL

    enum Step: Equatable {
        case signIn
        case twoFactor(ticket: String, methods: [String], expiresIn: Int)
        case signUp
        case forgotPassword
        case noAccess(URL?)
    }

    @State private var step: Step = .signIn
    let onCancel: (() -> Void)?

    public init(onCancel: (() -> Void)? = nil) {
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle.portrait")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.tint)
                Text("InterlinedList").font(.largeTitle.weight(.semibold))
            }
            Group {
                switch step {
                case .signIn:
                    SignInForm(onOutcome: handle, onSignUp: { step = .signUp }, onForgot: { step = .forgotPassword })
                case .twoFactor(let ticket, let methods, let expiresIn):
                    TwoFactorForm(ticket: ticket, methods: methods, expiresIn: expiresIn,
                                  onOutcome: handle, onRestart: { step = .signIn })
                case .signUp:
                    SignUpForm(onBack: { step = .signIn })
                case .forgotPassword:
                    ForgotPasswordForm(onBack: { step = .signIn })
                case .noAccess(let url):
                    VStack(spacing: 12) {
                        Text("Your access to InterlinedList has been removed.").font(.headline)
                        if let url { Button("Learn more") { openURL(url) } }
                        Button("Back") { step = .signIn }
                    }
                    .accessibilityIdentifier("no-access")
                }
            }
            .frame(width: 340)
            if let onCancel {
                Button("Cancel", action: onCancel).buttonStyle(.link)
            }
        }
        .padding(40)
    }

    private func handle(_ outcome: SignInOutcome) {
        switch outcome {
        case .signedIn: step = .signIn
        case .twoFactorRequired(let ticket, let methods, let expiresIn):
            step = .twoFactor(ticket: ticket, methods: methods, expiresIn: expiresIn)
        case .noAccess(let url): step = .noAccess(url)
        }
    }
}

struct SignInForm: View {
    @Environment(AccountManager.self) private var accounts
    @State private var email = ""
    @State private var password = ""
    @State private var action = ActionState()
    let onOutcome: (SignInOutcome) -> Void
    let onSignUp: () -> Void
    let onForgot: () -> Void

    var body: some View {
        Form {
            TextField("Email", text: $email)
                .textContentType(isUITesting ? nil : .username)
                .accessibilityIdentifier("sign-in-email")
            SecureField("Password", text: $password)
                .textContentType(isUITesting ? nil : .password)
                .accessibilityIdentifier("sign-in-password")
                .onSubmit(submit)
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Forgot your password?", action: onForgot).buttonStyle(.link)
                Spacer()
                Button(action: submit) {
                    if action.isRunning { ProgressView().controlSize(.small) } else { Text("Sign In") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(email.isEmpty || password.isEmpty || action.isRunning)
                .accessibilityIdentifier("sign-in-submit")
            }
            Divider()
            HStack {
                Text("New to InterlinedList?").foregroundStyle(.secondary)
                Button("Create account", action: onSignUp).accessibilityIdentifier("show-sign-up")
            }
        }
        .formStyle(.columns)
    }

    private func submit() {
        Task {
            await action.run {
                let outcome = try await accounts.signIn(email: email, password: password)
                onOutcome(outcome)
            }
        }
    }
}

struct TwoFactorForm: View {
    @Environment(AccountManager.self) private var accounts
    let ticket: String
    let methods: [String]
    let expiresIn: Int
    let onOutcome: (SignInOutcome) -> Void
    let onRestart: () -> Void
    @State private var code = ""
    @State private var useRecovery = false
    @State private var action = ActionState()
    @State private var deadline = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Two-factor authentication").font(.headline)
            Text(useRecovery ? "Enter one of your recovery codes." : "Enter the code from your authenticator app.")
                .foregroundStyle(.secondary)
            TextField(useRecovery ? "Recovery code" : "6-digit code", text: $code)
                .textContentType(isUITesting ? nil : .oneTimeCode)
                .font(.title3.monospaced())
                .accessibilityIdentifier("two-factor-code")
                .onSubmit(submit)
                .onChange(of: code) { _, value in
                    if !useRecovery, value.filter(\.isNumber).count == 6 { submit() }
                }
            if let error = action.error { ErrorBanner(error) }
            HStack {
                if methods.contains("recovery_code") {
                    Button(useRecovery ? "Use an authenticator code" : "Use a recovery code instead") {
                        useRecovery.toggle()
                        code = ""
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("use-recovery-code")
                }
                Spacer()
                Button("Verify", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.isEmpty || action.isRunning)
                    .accessibilityIdentifier("two-factor-submit")
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = Int(deadline.timeIntervalSince(context.date))
                if remaining <= 0 {
                    Button("This sign-in expired. Start again.", action: onRestart).buttonStyle(.link)
                }
            }
        }
        .onAppear { deadline = .now.addingTimeInterval(TimeInterval(expiresIn)) }
    }

    private func submit() {
        guard !action.isRunning else { return }
        Task {
            await action.run {
                let trimmed = code.trimmingCharacters(in: .whitespaces)
                let outcome = try await accounts.verifyTwoFactor(
                    ticket: ticket,
                    code: useRecovery ? nil : trimmed.filter(\.isNumber),
                    recoveryCode: useRecovery ? trimmed : nil
                )
                onOutcome(outcome)
            }
        }
    }
}

struct SignUpForm: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(\.openURL) private var openURL
    @State private var email = ""
    @State private var displayName = ""
    @State private var password = ""
    @State private var agreed = false
    @State private var action = ActionState()
    let onBack: () -> Void

    private var passwordOK: Bool { (12...128).contains(password.count) }

    var body: some View {
        Form {
            TextField("Display name", text: $displayName).accessibilityIdentifier("sign-up-name")
            TextField("Email", text: $email).textContentType(isUITesting ? nil : .username).accessibilityIdentifier("sign-up-email")
            SecureField("Password (12–128 characters)", text: $password)
                .textContentType(isUITesting ? nil : .newPassword)
                .accessibilityIdentifier("sign-up-password")
            if !password.isEmpty && !passwordOK {
                Text("Use 12 to 128 characters.").font(.caption).foregroundStyle(.orange)
            }
            Toggle(isOn: $agreed) {
                HStack(spacing: 4) {
                    Text("I agree to the")
                    Button("Terms of Service") { openURL(Terms.termsURL) }.buttonStyle(.link)
                    Text("and")
                    Button("EULA") { openURL(Terms.eulaURL) }.buttonStyle(.link)
                }
            }
            .accessibilityIdentifier("sign-up-terms")
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Back", action: onBack)
                Spacer()
                Button("Create Account") {
                    Task {
                        await action.run {
                            _ = try await accounts.signUp(email: email, password: password, displayName: displayName,
                                                          acceptedTermsVersion: Terms.bundledVersion)
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!agreed || !passwordOK || email.isEmpty || displayName.isEmpty || action.isRunning)
                .accessibilityIdentifier("sign-up-submit")
            }
        }
        .formStyle(.columns)
    }
}

struct ForgotPasswordForm: View {
    @Environment(AccountManager.self) private var accounts
    @State private var email = ""
    @State private var sent = false
    @State private var action = ActionState()
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reset your password").font(.headline)
            if sent {
                Text("If an account exists for \(email), a reset link is on its way.")
                    .accessibilityIdentifier("reset-sent")
            } else {
                TextField("Email", text: $email).accessibilityIdentifier("reset-email")
                if let error = action.error { ErrorBanner(error) }
            }
            HStack {
                Button("Back", action: onBack)
                Spacer()
                if !sent {
                    Button("Send Reset Link") {
                        Task {
                            await action.run {
                                try await accounts.requestPasswordReset(email: email)
                                sent = true
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(email.isEmpty || action.isRunning)
                    .accessibilityIdentifier("reset-submit")
                }
            }
        }
    }
}
