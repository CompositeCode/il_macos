import AppKit
import ILCore
import ILDesign
import SwiftUI

/// Settings → Profile (13.1). Display name and avatar belong to SubstratalApps.
struct ProfileSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var bio = ""
    @State private var pronouns = ""
    @State private var location = ""
    @State private var links = ["", "", "", ""]
    @State private var action = ActionState()
    @State private var saved = false

    var body: some View {
        Form {
            Section("Name and avatar") {
                LabeledContent("Display name", value: session.me.displayName)
                Button("Edit in your SubstratalApps account") { openURL(URL(string: "https://interlinedlist.com/settings/profile")!) }
                    .buttonStyle(.link)
                Text("Avatars are PNG, JPEG or WebP, up to 2 MB and 2048 × 2048, and are shared by every SubstratalApps app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("About") {
                VStack(alignment: .leading) {
                    TextField("Bio (Markdown)", text: $bio, axis: .vertical).lineLimit(3...6).accessibilityIdentifier("profile-bio")
                    Text("\(bio.count) / 500").font(.caption).foregroundStyle(bio.count > 500 ? .red : .secondary)
                }
                TextField("Pronouns", text: $pronouns)
                TextField("Location", text: $location)
                ForEach(0..<4, id: \.self) { index in
                    TextField("Link \(index + 1)", text: $links[index])
                }
            }
            Section("Handle") {
                LabeledContent("Handle", value: "@\(session.handle)")
                if let next = ISO8601.date(session.me.handleChangeAvailableAt) {
                    Text("You can change it again on \(next.formatted(date: .long, time: .omitted)).").font(.caption)
                } else {
                    Text("You can change your handle once every 30 days. The old one redirects for 90 days.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = action.error { ErrorBanner(error) }
            HStack {
                if saved { Label("Saved", systemImage: "checkmark").foregroundStyle(.green) }
                Spacer()
                Button("Save Profile") {
                    Task {
                        await action.run {
                            let me = try await session.profileService.update(bio: bio, pronouns: pronouns, location: location, links: links)
                            session.replaceMe(me)
                            saved = true
                        }
                    }
                }
                .disabled(bio.count > 500 || action.isRunning)
                .accessibilityIdentifier("profile-save")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Profile")
        .onAppear {
            bio = session.me.bio ?? ""
            pronouns = session.me.pronouns ?? ""
            location = session.me.locationLabel ?? ""
            let existing = session.me.links.map(\.url)
            links = (existing + ["", "", "", ""]).prefix(4).map { $0 }
        }
    }
}

/// Settings → Account (13.2).
struct FullAccountSettings: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var email: AccountService.EmailState?
    @State private var newEmail = ""
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var devices: [AccountService.Device] = []
    @State private var enrollment: AccountService.TotpEnrollment?
    @State private var totpCode = ""
    @State private var recoveryCodes: [String] = []
    @State private var disableCode = ""
    @State private var deletionHandle = ""
    @State private var deletionScheduled: Date?
    @State private var runner = StepUpRunner()
    @State private var message: String?

    var body: some View {
        Form {
            if let error = runner.error { ErrorBanner(error) }
            if let message { Label(message, systemImage: "checkmark.circle").foregroundStyle(.green) }
            Section("Email") {
                LabeledContent("Email", value: email?.email ?? "…")
                LabeledContent("Verified", value: (email?.verified ?? session.me.emailVerified) ? "Yes" : "Not yet")
                if let pending = email?.pendingEmail { Text("Waiting for you to confirm \(pending).").font(.caption) }
                if !(email?.verified ?? true) {
                    Button("Resend Verification Email") { Task { await runner.run { try await session.account.resendVerification(); message = "Verification email sent." } } }
                }
                HStack {
                    TextField("New email", text: $newEmail)
                    Button("Change Email") { Task { await runner.run { email = try await session.account.changeEmail(newEmail); newEmail = "" } } }
                        .disabled(newEmail.isEmpty)
                }
            }
            Section("Password") {
                SecureField("Current password", text: $currentPassword)
                SecureField("New password (12–128 characters)", text: $newPassword)
                Button("Change Password") {
                    Task {
                        await runner.run {
                            try await session.account.changePassword(current: currentPassword, new: newPassword)
                            currentPassword = ""
                            newPassword = ""
                            message = "Password changed."
                        }
                    }
                }
                .disabled(currentPassword.isEmpty || !(12...128).contains(newPassword.count))
            }
            twoFactorSection
            Section("Sessions") {
                ForEach(devices) { device in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(device.label ?? device.kind.capitalized)
                            Text("Signed in \(device.createdAt?.formatted(date: .abbreviated, time: .omitted) ?? "")").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Sign Out") { Task { await runner.run { try await session.account.revokeSession(device.id); await loadDevices() } } }
                    }
                }
                Button("Sign Out All Others") { Task { await runner.run { try await session.account.revokeOtherSessions(); await loadDevices() } } }
            }
            Section("Accounts on this Mac (up to \(AccountManager.maxAccounts))") {
                ForEach(accounts.accounts) { account in
                    HStack {
                        Text("\(account.displayName) @\(account.handle)")
                        if account.id == session.id { Text("Current").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if account.id != session.id { Button("Switch") { Task { await accounts.switchTo(accountID: account.id) } } }
                        Button("Sign Out") { Task { await accounts.signOut(accountID: account.id) } }
                            .accessibilityIdentifier("sign-out-\(account.handle)")
                    }
                }
            }
            deletionSection
        }
        .formStyle(.grouped)
        .navigationTitle("Account")
        .stepUp(runner)
        .task {
            email = try? await session.account.email()
            await loadDevices()
        }
        .sheet(isPresented: Binding(get: { !recoveryCodes.isEmpty }, set: { if !$0 { recoveryCodes = [] } })) {
            RecoveryCodesSheet(codes: recoveryCodes) { recoveryCodes = [] }
        }
    }

    private var twoFactorSection: some View {
        Section("Two-factor authentication") {
            if email?.mfaEnabled == true {
                Label("On", systemImage: "checkmark.shield").foregroundStyle(.green)
                HStack {
                    TextField("Code or recovery code", text: $disableCode)
                    Button("Turn Off") {
                        Task {
                            await runner.run {
                                let isRecovery = disableCode.contains("-")
                                try await session.account.disableTotp(code: isRecovery ? nil : disableCode, recoveryCode: isRecovery ? disableCode : nil)
                                disableCode = ""
                                email = try await session.account.email()
                            }
                        }
                    }
                    .disabled(disableCode.isEmpty)
                }
            } else if let enrollment {
                Text("Add this to your authenticator app, then enter the code it shows.")
                Text(enrollment.secret).font(.body.monospaced()).textSelection(.enabled).accessibilityIdentifier("totp-secret")
                Link("Open in authenticator", destination: URL(string: enrollment.otpauthURI) ?? URL(string: "otpauth://")!)
                HStack {
                    TextField("6-digit code", text: $totpCode).accessibilityIdentifier("totp-code")
                    Button("Confirm") {
                        Task {
                            await runner.run {
                                recoveryCodes = try await session.account.confirmTotp(code: totpCode)
                                self.enrollment = nil
                                totpCode = ""
                                email = try await session.account.email()
                            }
                        }
                    }
                    .disabled(totpCode.isEmpty)
                    .accessibilityIdentifier("totp-confirm")
                }
            } else {
                Text("Off").foregroundStyle(.secondary)
                Button("Set Up Authenticator App") { Task { await runner.run { enrollment = try await session.account.startTotp() } } }
                    .accessibilityIdentifier("totp-setup")
            }
        }
    }

    private var deletionSection: some View {
        Section("Delete account") {
            if let deletionScheduled {
                Text("Your account will be permanently deleted on \(deletionScheduled.formatted(date: .long, time: .omitted)).")
                Button("Cancel Deletion") { Task { await runner.run { try await session.account.cancelDeletion(); self.deletionScheduled = nil } } }
            } else {
                Text("Your profile is removed straight away and permanently deleted after 7 days; your content is purged within 30 days. Deleting doesn't cancel a Standard subscription. Export your data first if you want a copy.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Type @\(session.handle) to confirm", text: $deletionHandle)
                Button("Delete Account…", role: .destructive) {
                    Task { await runner.run { deletionScheduled = try await session.account.requestDeletion(reason: nil) } }
                }
                .disabled(deletionHandle.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")) != session.handle)
                Button("Delete on the website instead") { openURL(URL(string: "https://interlinedlist.com/settings/account")!) }
                    .buttonStyle(.link)
            }
        }
    }

    private func loadDevices() async {
        devices = (try? await session.account.devices()) ?? []
    }
}

/// Recovery codes are shown once: copy, save or print before closing.
struct RecoveryCodesSheet: View {
    let codes: [String]
    let done: () -> Void
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save your recovery codes").font(.headline)
            Text("Each code works once. They won't be shown again.").foregroundStyle(.secondary)
            Text(codes.joined(separator: "\n")).font(.body.monospaced()).textSelection(.enabled)
                .accessibilityIdentifier("recovery-codes")
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(codes.joined(separator: "\n"), forType: .string)
                }
                Button("Save as Text File…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "InterlinedList recovery codes.txt"
                    if panel.runModal() == .OK, let url = panel.url { try? codes.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }
                }
            }
            Toggle("I have saved these", isOn: $saved).accessibilityIdentifier("recovery-saved")
            HStack { Spacer(); Button("Done", action: done).keyboardShortcut(.defaultAction).disabled(!saved) }
        }
        .padding(16)
        .frame(width: 400)
    }
}

/// Settings → Subscription (13.3). Native apps don't take payment.
struct SubscriptionSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var action = ActionState()

    var body: some View {
        Form {
            if let plan = session.plan {
                LabeledContent("Plan", value: plan.plan == .standard ? "Standard" : "Free")
                if plan.plan == .free {
                    LabeledContent("Lists you own", value: "\(plan.usage.lists) of \(plan.freeLimits.lists)")
                    LabeledContent("Documents you own", value: "\(plan.usage.documents) of \(plan.freeLimits.documents)")
                    LabeledContent("Scheduled messages", value: "\(plan.usage.scheduledMessages) of \(plan.freeLimits.scheduledMessages)")
                    if let url = plan.upgradeUrl.flatMap(URL.init(string:)) {
                        Button("Upgrade to Standard…") { openURL(url) }.accessibilityIdentifier("upgrade")
                    }
                } else {
                    Button("Manage Billing…") {
                        Task {
                            await action.run {
                                if let url = try await session.account.subscriptionPortalURL(returnURL: "interlinedlist://settings/subscription") { openURL(url) }
                            }
                        }
                    }
                }
            }
            if let error = action.error { ErrorBanner(error) }
            Text("Plan changes show up when you come back to the app.").font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .navigationTitle("Subscription")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await session.reload() }
        }
    }
}

/// Settings → Notifications (13.5): every category × in-app, push, email.
struct NotificationSettings: View {
    @Environment(Session.self) private var session
    @State private var matrix: [String: NotificationPreferencesService.Channels] = [:]
    @State private var error: ILError?

    private static let labels: [String: String] = [
        "social.follow": "New follower", "social.follow_request": "Follow request", "social.follow_approved": "Follow request approved",
        "org.membership": "Organization membership changes", "message.reply": "Reply", "message.mention": "Mention",
        "message.dig": "Digs", "message.push": "Pushes", "message.scheduled_published": "Scheduled message published",
        "org.message": "New posts in your organizations", "syndication.failed": "Cross-post failed",
        "integration.reconnect": "Connected account needs attention", "share.granted": "Something was shared with you",
        "share.invite": "Share invitation", "list.row_comment": "List row comment or mention", "doc.comment": "Document comment or mention",
        "list.mention": "Mention in a list row", "doc.mention": "Mention in a document", "watch.digest": "Watched items changed",
        "dm.message": "Direct message", "moderation.report_update": "Report status update", "account.standing": "Account standing change",
    ]

    var body: some View {
        let bind = SettingBinding(session: session) { error = $0 }
        Form {
            if let error { ErrorBanner(error) }
            Section {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Notification").bold()
                        Text("In-app").bold()
                        Text("Push").bold()
                        Text("Email").bold()
                    }
                    ForEach(matrix.keys.sorted(by: { (Self.labels[$0] ?? $0) < (Self.labels[$1] ?? $1) }), id: \.self) { key in
                        GridRow {
                            Text(Self.labels[key] ?? key)
                            Toggle("", isOn: binding(key, \.inApp)).labelsHidden()
                            Toggle("", isOn: binding(key, \.push)).labelsHidden()
                            Picker("", selection: emailBinding(key)) {
                                Text("Immediately").tag("immediate")
                                Text("Daily digest").tag("digest")
                                Text("Off").tag("off")
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        .accessibilityIdentifier("notif-\(key)")
                    }
                }
            }
            Section("Delivery") {
                Stepper("Daily digest at \(session.settings?.resolved.digestHour ?? 8):00",
                        value: bind.int("digest_hour", session.settings?.resolved.digestHour ?? 8), in: 0...23)
                Text("Push notifications on this Mac arrive with the signed release (Phase 8). Until then the app notifies while it's running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Notifications")
        .task { do { matrix = try await session.notificationPreferences.load() } catch { self.error = ILError.from(error) } }
    }

    private func binding(_ key: String, _ path: WritableKeyPath<NotificationPreferencesService.Channels, Bool>) -> Binding<Bool> {
        Binding(get: { matrix[key]?[keyPath: path] ?? false }, set: { value in
            matrix[key]?[keyPath: path] = value
            save()
        })
    }

    private func emailBinding(_ key: String) -> Binding<String> {
        Binding(get: { matrix[key]?.email ?? "off" }, set: { value in
            matrix[key]?.email = value
            save()
        })
    }

    private func save() {
        let snapshot = matrix
        Task {
            do { matrix = try await session.notificationPreferences.save(snapshot) } catch { self.error = ILError.from(error) }
        }
    }
}

/// Settings → Developer (13.8).
struct DeveloperSettings: View {
    @Environment(Session.self) private var session
    @State private var tokens: [DeveloperService.Token] = []
    @State private var webhooks: [DeveloperService.Webhook] = []
    @State private var name = ""
    @State private var scopes: Set<String> = []
    @State private var days = 90
    @State private var hookURL = ""
    @State private var hookEvents: Set<String> = ["message.created"]
    @State private var revealed: String?
    @State private var runner = StepUpRunner()

    var body: some View {
        Form {
            if let error = runner.error { ErrorBanner(error) }
            if let revealed {
                Section("Copy this now — it's shown only once") {
                    Text(revealed).font(.body.monospaced()).textSelection(.enabled).accessibilityIdentifier("revealed-secret")
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(revealed, forType: .string)
                    }
                    Button("Done") { self.revealed = nil }
                }
            }
            Section("API tokens (up to 20)") {
                ForEach(tokens) { token in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(token.name)
                            Text("\(token.prefix)… · \(token.scopes.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Revoke", role: .destructive) { Task { await runner.run { try await session.developer.revokeToken(token.id); await load() } } }
                    }
                }
                TextField("Name (for example: Document sync on my Mac)", text: $name).accessibilityIdentifier("token-name")
                Button("For a sync app or CLI") {
                    scopes = ["documents:read", "documents:write"]
                    if name.isEmpty { name = "Document sync on \(Host.current().localizedName ?? "this Mac")" }
                }
                .buttonStyle(.link)
                DisclosureGroup("Scopes (\(scopes.count))") {
                    ForEach(DeveloperService.scopes, id: \.self) { scope in
                        Toggle(scope, isOn: Binding(get: { scopes.contains(scope) }, set: { if $0 { scopes.insert(scope) } else { scopes.remove(scope) } }))
                    }
                }
                Picker("Expires after", selection: $days) {
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("365 days").tag(365)
                }
                Button("Create Token") {
                    Task {
                        await runner.run {
                            revealed = try await session.developer.createToken(name: name, scopes: Array(scopes).sorted(), days: days)
                            name = ""
                            await load()
                        }
                    }
                }
                .disabled(name.isEmpty || scopes.isEmpty || tokens.count >= 20)
                .accessibilityIdentifier("token-create")
            }
            Section("Webhooks (up to 5)") {
                ForEach(webhooks) { hook in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(hook.url)
                            Text("\(hook.status) · \(hook.events.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu("Actions") {
                            Button(hook.status == "paused" ? "Resume" : "Pause") {
                                Task { await runner.run { try await session.developer.setWebhookPaused(hook.id, hook.status != "paused"); await load() } }
                            }
                            Button("Send Test") { Task { await runner.run { try await session.developer.testWebhook(hook.id) } } }
                            Button("Rotate Secret") { Task { await runner.run { revealed = try await session.developer.rotateSecret(hook.id) } } }
                            Button("Delete", role: .destructive) { Task { await runner.run { try await session.developer.deleteWebhook(hook.id); await load() } } }
                        }
                        .fixedSize()
                    }
                }
                TextField("https://example.com/webhook", text: $hookURL)
                DisclosureGroup("Events (\(hookEvents.count))") {
                    ForEach(DeveloperService.webhookEvents, id: \.self) { event in
                        Toggle(event, isOn: Binding(get: { hookEvents.contains(event) }, set: { if $0 { hookEvents.insert(event) } else { hookEvents.remove(event) } }))
                    }
                }
                Button("Add Webhook") {
                    Task {
                        await runner.run {
                            revealed = try await session.developer.createWebhook(url: hookURL, events: Array(hookEvents).sorted())
                            hookURL = ""
                            await load()
                        }
                    }
                }
                .disabled(URL(string: hookURL)?.scheme?.hasPrefix("http") != true || hookEvents.isEmpty || webhooks.count >= 5)
            }
            Link("API reference", destination: URL(string: "https://interlinedlist.com/developers/api")!)
        }
        .formStyle(.grouped)
        .navigationTitle("Developer")
        .stepUp(runner)
        .task { await load() }
    }

    private func load() async {
        tokens = (try? await session.developer.tokens()) ?? []
        webhooks = (try? await session.developer.webhooks()) ?? []
    }
}

/// Settings → Data (13.9): exports and imports.
struct DataSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var kinds: Set<String> = ["messages", "lists", "list_rows", "documents"]
    @State private var format = "json"
    @State private var scope = "mine"
    @State private var exports: [DataService.Job] = []
    @State private var importing = false
    @State private var importKind = "markdown_zip"
    @State private var importStatus: String?
    @State private var action = ActionState()

    var body: some View {
        Form {
            if let error = action.error { ErrorBanner(error) }
            Section("Export") {
                ForEach(DataService.kinds, id: \.self) { kind in
                    Toggle(kind.replacingOccurrences(of: "_", with: " ").capitalized, isOn: Binding(
                        get: { kinds.contains(kind) },
                        set: { if $0 { kinds.insert(kind) } else { kinds.remove(kind) } }
                    ))
                    .disabled(format == "md" && (kind == "follows" || kind == "bookmarks"))
                }
                Picker("Format", selection: $format) {
                    Text("CSV (spreadsheets)").tag("csv")
                    Text("JSON (lossless)").tag("json")
                    Text("Markdown").tag("md")
                }
                Picker("Scope", selection: $scope) {
                    Text("Mine").tag("mine")
                    Text("Shared with me").tag("shared")
                    Text("Everything").tag("all")
                }
                Button("Start Export") {
                    Task {
                        await action.run {
                            let chosen = kinds.filter { format != "md" || ($0 != "follows" && $0 != "bookmarks") }
                            _ = try await session.data.startExport(kinds: Array(chosen).sorted(), format: format, scope: scope)
                            exports = try await session.data.exports()
                        }
                    }
                }
                .disabled(kinds.isEmpty || action.isRunning)
                .accessibilityIdentifier("export-start")
                ForEach(exports) { job in
                    HStack {
                        Text(job.createdAt?.formatted() ?? job.id)
                        Text(job.status).foregroundStyle(.secondary)
                        Spacer()
                        if job.status == "ready" {
                            Button("Get Link") {
                                Task { await action.run { if let url = try await session.data.export(job.id).downloadURL { openURL(url) } } }
                            }
                        }
                    }
                }
            }
            Section("Import") {
                Picker("Import", selection: $importKind) {
                    Text("Zip of Markdown → documents").tag("markdown_zip")
                    Text("Mastodon archive → messages").tag("mastodon_archive")
                    Text("Bluesky repository (CAR) → messages").tag("bluesky_car")
                }
                Text("CSV into a list is in Lists → Import CSV. Imported messages are private by default.").font(.caption).foregroundStyle(.secondary)
                Button("Choose File…") { importing = true }
                if let importStatus { Text(importStatus).accessibilityIdentifier("import-status") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Data")
        .task { exports = (try? await session.data.exports()) ?? [] }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            Task {
                await action.run {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    let media = try await session.media.upload(data, filename: url.lastPathComponent,
                                                               contentType: MediaService.contentType(for: url), purpose: "import")
                    _ = try await session.media.waitUntilReady(media)
                    let job = try await session.data.startImport(kind: importKind, mediaID: media)
                    importStatus = "Import \(try await session.data.importJob(job).status)."
                }
            }
        }
    }
}
