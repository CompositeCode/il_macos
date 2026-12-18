import ILCore
import SwiftUI

/// Runs actions that may need step-up (SPECIFICATION.md 3.2): on `403 reauthentication_required`
/// it asks for a two-factor or recovery code, re-authenticates and replays the action once.
@MainActor
@Observable
public final class StepUpRunner {
    public var error: ILError?
    public var isRunning = false
    public var needsCode = false
    public var needsTwoFactorSetup = false
    @ObservationIgnored private var pending: (@MainActor () async throws -> Void)?

    public init() {}

    public func run(_ work: @escaping @MainActor () async throws -> Void) async {
        error = nil
        isRunning = true
        defer { isRunning = false }
        do {
            try await work()
        } catch {
            let failure = ILError.from(error)
            if failure.isReauthenticationRequired {
                pending = work
                needsCode = true
            } else if failure.code == "mfa_not_enabled" {
                needsTwoFactorSetup = true
                self.error = failure
            } else {
                self.error = failure
            }
        }
    }

    public func verify(session: Session, code: String, isRecovery: Bool) async {
        do {
            try await session.stepUp.reauthenticate(code: isRecovery ? nil : code, recoveryCode: isRecovery ? code : nil)
            needsCode = false
            if let pending {
                self.pending = nil
                await run(pending)
            }
        } catch {
            self.error = ILError.from(error)
        }
    }

    public func cancel() {
        pending = nil
        needsCode = false
    }
}

/// The step-up prompt: a two-factor code or a recovery code; there's no password step-up.
public struct StepUpSheet: View {
    @Environment(Session.self) private var session
    let runner: StepUpRunner
    @State private var code = ""
    @State private var recovery = false

    public init(runner: StepUpRunner) { self.runner = runner }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Confirm it's you").font(.headline)
            Text(recovery ? "Enter one of your recovery codes." : "Enter the code from your authenticator app. This lasts 10 minutes.")
                .foregroundStyle(.secondary)
            TextField(recovery ? "Recovery code" : "6-digit code", text: $code)
                .font(.title3.monospaced())
                .accessibilityIdentifier("step-up-code")
            if let error = runner.error { ErrorBanner(error) }
            HStack {
                Button(recovery ? "Use an authenticator code" : "Use a recovery code") { recovery.toggle(); code = "" }
                    .buttonStyle(.link)
                Spacer()
                Button("Cancel", role: .cancel) { runner.cancel() }.keyboardShortcut(.cancelAction)
                Button("Confirm") { Task { await runner.verify(session: session, code: code, isRecovery: recovery) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.isEmpty)
                    .accessibilityIdentifier("step-up-confirm")
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}

public extension View {
    /// Presents the step-up prompt for a runner.
    func stepUp(_ runner: StepUpRunner) -> some View {
        sheet(isPresented: Binding(get: { runner.needsCode }, set: { if !$0 { runner.cancel() } })) {
            StepUpSheet(runner: runner)
        }
    }
}
