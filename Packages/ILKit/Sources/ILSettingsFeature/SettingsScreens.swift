import ILCore
import ILDesign
import SwiftUI

/// The Settings window's sections, in the website's order (SPECIFICATION.md 13).
public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case profile, account, subscription, preferences, notifications, privacy, integrations, developer, data
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .profile: "Profile"
        case .account: "Account"
        case .subscription: "Subscription"
        case .preferences: "Preferences"
        case .notifications: "Notifications"
        case .privacy: "Privacy & Safety"
        case .integrations: "Integrations"
        case .developer: "Developer"
        case .data: "Data"
        }
    }

    public var systemImage: String {
        switch self {
        case .profile: "person.crop.circle"
        case .account: "key"
        case .subscription: "creditcard"
        case .preferences: "slider.horizontal.3"
        case .notifications: "bell"
        case .privacy: "hand.raised"
        case .integrations: "link"
        case .developer: "hammer"
        case .data: "externaldrive"
        }
    }
}

public struct SettingsRoot: View {
    @Environment(AccountManager.self) private var accounts
    @State private var section: SettingsSection? = .preferences

    public init() {}

    public var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $section) { item in
                Label(item.title, systemImage: item.systemImage).tag(item)
                    .accessibilityIdentifier("settings-\(item.rawValue)")
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            if let session = accounts.active {
                Group {
                    switch section ?? .preferences {
                    case .preferences: PreferencesSettings()
                    case .privacy: PrivacySettings()
                    case .account: AccountSettings()
                    case .integrations: IntegrationsSettings()
                    default: LaterSettings(section: section ?? .preferences)
                    }
                }
                .environment(session)
                .frame(minWidth: 460, minHeight: 420)
            } else {
                PlaceholderView("Sign in to change settings", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .frame(minWidth: 700, minHeight: 480)
    }
}

/// Binds a settings key, saving immediately and rolling back on failure.
@MainActor
struct SettingBinding {
    let session: Session
    let report: (ILError?) -> Void

    func bool(_ key: String, _ current: Bool) -> Binding<Bool> {
        Binding(get: { current }, set: { value in save([key: .bool(value)]) })
    }

    func string(_ key: String, _ current: String) -> Binding<String> {
        Binding(get: { current }, set: { value in save([key: .string(value)]) })
    }

    func int(_ key: String, _ current: Int) -> Binding<Int> {
        Binding(get: { current }, set: { value in save([key: .number(Double(value))]) })
    }

    func save(_ values: [String: JSONValue]) {
        Task {
            do {
                try await session.updateSettings(values)
                report(nil)
            } catch {
                report(ILError.from(error))
            }
        }
    }
}

struct PreferencesSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var error: ILError?
    @State private var softLimit = 666.0

    var body: some View {
        let resolved = session.settings?.resolved
        let bind = SettingBinding(session: session) { error = $0 }
        Form {
            if let error { ErrorBanner(error) }
            Section("Appearance") {
                LabeledContent("Mode") {
                    HStack {
                        Text((session.settings?.global.theme?.rawValue ?? "system").capitalized)
                        Button("Edit in your SubstratalApps account") { openURL(URL(string: "https://interlinedlist.com/settings/preferences")!) }
                            .buttonStyle(.link)
                    }
                }
                Picker("Feed density", selection: bind.string("density", resolved?.density?.rawValue ?? "comfortable")) {
                    Text("Comfortable").tag("comfortable")
                    Text("Compact").tag("compact")
                }
                .accessibilityIdentifier("pref-density")
            }
            Section("Time zone and language") {
                LabeledContent("Time zone", value: session.settings?.global.timezone ?? TimeZone.current.identifier)
                LabeledContent("Language", value: session.settings?.global.locale ?? "en")
                Text("These belong to your SubstratalApps account and follow you across its apps.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Messages") {
                Picker("Default visibility", selection: bind.string("default_visibility", resolved?.defaultVisibility?.rawValue ?? "public")) {
                    Text("Public").tag("public")
                    Text("Followers").tag("followers")
                    Text("Only me").tag("private")
                }
                .accessibilityIdentifier("pref-default-visibility")
                Stepper("Messages per page: \(resolved?.messagesPerPage ?? 30)",
                        value: bind.int("messages_per_page", resolved?.messagesPerPage ?? 30), in: 10...100, step: 10)
                HStack {
                    Text("Max message length")
                    Slider(value: $softLimit, in: 100...5000, step: 1) { editing in
                        if !editing { bind.save(["message_soft_limit": .number(softLimit.rounded())]) }
                    }
                    Text("\(Int(softLimit))").monospacedDigit().frame(width: 44)
                }
                .accessibilityIdentifier("pref-message-length")
            }
            Section("Timeline") {
                Picker("Default timeline", selection: bind.string("default_timeline_tab", resolved?.defaultTimelineTab?.rawValue ?? "following")) {
                    ForEach(TimelineTab.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Remember the last tab I open", isOn: bind.bool("remember_timeline_tab", resolved?.rememberTimelineTab ?? false))
                Toggle("Show replies in timeline", isOn: bind.bool("show_replies_in_timeline", resolved?.showRepliesInTimeline ?? false))
                    .accessibilityIdentifier("pref-show-replies")
            }
            Section("Media and motion") {
                Toggle("Show link previews", isOn: bind.bool("link_previews", resolved?.linkPreviews ?? true))
                Toggle("Autoplay videos and GIFs", isOn: bind.bool("autoplay", resolved?.autoplay ?? true))
                Picker("Reduced motion", selection: bind.string("reduced_motion", resolved?.reducedMotion?.rawValue ?? "system")) {
                    Text("Follow macOS").tag("system")
                    Text("On").tag("on")
                    Text("Off").tag("off")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Preferences")
        .onAppear { softLimit = Double(resolved?.messageSoftLimit ?? 666) }
    }
}

struct PrivacySettings: View {
    @Environment(Session.self) private var session
    @State private var error: ILError?

    var body: some View {
        let projected = session.settings?.projected
        let bind = SettingBinding(session: session) { error = $0 }
        Form {
            if let error { ErrorBanner(error) }
            Section {
                Toggle("Private account", isOn: bind.bool("is_private", projected?.isPrivate ?? false))
                    .accessibilityIdentifier("privacy-private-account")
                Text("Only approved followers see your bio and posts. Existing followers stay, and each message keeps the visibility it was posted with.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Who can contact you") {
                Picker("Who can message you", selection: bind.string("dm_policy", projected?.dmPolicy.rawValue ?? "mutuals")) {
                    Text("People who follow each other").tag("mutuals")
                    Text("Anyone I follow").tag("following")
                    Text("Anyone").tag("anyone")
                }
                Picker("Who can mention you", selection: bind.string("mention_policy", projected?.mentionPolicy.rawValue ?? "anyone")) {
                    Text("Anyone").tag("anyone")
                    Text("People I follow").tag("following")
                    Text("Nobody").tag("nobody")
                }
            }
            Section("Discovery") {
                Toggle("Suggest my account to others and show me in people search",
                       isOn: bind.bool("discoverable", projected?.discoverable ?? true))
                Toggle("Ask search engines not to index my profile", isOn: bind.bool("noindex", projected?.noindex ?? false))
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Privacy & Safety")
    }
}

struct AccountSettings: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(Session.self) private var session

    var body: some View {
        Form {
            Section("Email") {
                LabeledContent("Verified", value: session.me.emailVerified ? "Yes" : "Not yet")
            }
            Section("Accounts on this Mac (up to \(AccountManager.maxAccounts))") {
                ForEach(accounts.accounts) { account in
                    HStack {
                        Text("\(account.displayName) @\(account.handle)")
                        if account.id == session.id { Text("Current").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if account.id != session.id {
                            Button("Switch") { Task { await accounts.switchTo(accountID: account.id) } }
                        }
                        Button("Sign Out") { Task { await accounts.signOut(accountID: account.id) } }
                            .accessibilityIdentifier("sign-out-\(account.handle)")
                    }
                }
            }
            Section {
                Text("Password, two-factor authentication, sessions and account deletion arrive in Phase 6.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Account")
    }
}

/// Connected accounts are managed on the website (decision D-6).
struct IntegrationsSettings: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Text("Cross-posting and GitHub accounts are connected and managed on the website, so there's one place to manage them. The Mac app uses them for cross-posting and GitHub-backed lists, never for signing in.")
            Button("Manage connected accounts on the website…") {
                openURL(URL(string: "https://interlinedlist.com/settings/integrations")!)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Integrations")
    }
}

struct LaterSettings: View {
    let section: SettingsSection
    @Environment(\.openURL) private var openURL

    var body: some View {
        PlaceholderView(section.title, systemImage: section.systemImage,
                        message: "This section is built in Phase 6. Until then, use it on the website.")
            .toolbar {
                Button("Open on the Website") {
                    openURL(URL(string: "https://interlinedlist.com/settings/\(section.rawValue)")!)
                }
            }
    }
}
