import AppKit
import ILCore
import ILDesign
import SwiftUI

/// What a message row asks its container to do (navigation and sheets live above the row).
public struct MessageRowActions {
    public var openThread: (MessageItem) -> Void
    public var openProfile: (String) -> Void
    public var openTag: (String) -> Void
    public var reply: (MessageItem) -> Void
    public var quote: (MessageItem) -> Void
    public var edit: (MessageItem) -> Void
    public var report: (MessageItem) -> Void
    public var showHistory: (MessageItem) -> Void
    public var sendTo: (MessageItem) -> Void = { _ in }
    public var changed: (MessageItem) -> Void
    public var deleted: (String) -> Void

    public init(
        openThread: @escaping (MessageItem) -> Void = { _ in },
        openProfile: @escaping (String) -> Void = { _ in },
        openTag: @escaping (String) -> Void = { _ in },
        reply: @escaping (MessageItem) -> Void = { _ in },
        quote: @escaping (MessageItem) -> Void = { _ in },
        edit: @escaping (MessageItem) -> Void = { _ in },
        report: @escaping (MessageItem) -> Void = { _ in },
        showHistory: @escaping (MessageItem) -> Void = { _ in },
        changed: @escaping (MessageItem) -> Void = { _ in },
        deleted: @escaping (String) -> Void = { _ in },
        sendTo: @escaping (MessageItem) -> Void = { _ in }
    ) {
        self.sendTo = sendTo
        self.openThread = openThread
        self.openProfile = openProfile
        self.openTag = openTag
        self.reply = reply
        self.quote = quote
        self.edit = edit
        self.report = report
        self.showHistory = showHistory
        self.changed = changed
        self.deleted = deleted
    }
}

public struct MessageRow: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    let message: MessageItem
    let actions: MessageRowActions
    @State private var showContent = false
    @State private var confirmDelete = false
    @State private var error: ILError?

    public init(_ message: MessageItem, actions: MessageRowActions) {
        self.message = message
        self.actions = actions
    }

    private var isMine: Bool { message.author?.id == session.id }

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(name: message.author?.displayName ?? "?", size: 36)
                .onTapGesture { if let handle = message.author?.handle { actions.openProfile(handle) } }
                // The avatar is the message's drag handle: drop it on a list or document to Send to… there.
                .sendToDraggable(.message(message.id), isEnabled: !message.deleted && message.status != "deleted",
                                 title: String(message.content.prefix(60)))
                .help("Drag onto a list or document to send this message there")
            VStack(alignment: .leading, spacing: 6) {
                header
                if message.deleted || message.status == "deleted" {
                    Text("This message was deleted.").italic().foregroundStyle(.secondary)
                } else {
                    content
                    if let subject = message.subject?.value { quoted(subject) }
                    if !message.tags.isEmpty { tagRow }
                    actionBar
                }
                if let error { ErrorBanner(error) }
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message-\(message.id)")
        .confirmationDialog("Delete this message?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("Delete removes the message now and purges it after 30 days. Replies stay under a deleted placeholder. Any cross-posted copies are deleted too.")
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(message.author?.displayName ?? "Unknown").fontWeight(.semibold)
            Text("@\(message.author?.handle ?? "")").foregroundStyle(.secondary)
            visibilityGlyph
            if message.edited {
                Button("edited") { actions.showHistory(message) }
                    .buttonStyle(.link).font(.caption)
                    .accessibilityIdentifier("edited-badge")
            }
            Spacer()
            if message.status == "scheduled", let date = message.scheduledAt {
                Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock").font(.caption)
            } else {
                TimeLabel(message.displayDate).font(.caption).foregroundStyle(.secondary)
            }
            moreMenu
        }
    }

    @ViewBuilder private var visibilityGlyph: some View {
        switch message.visibility {
        case "followers": Image(systemName: "person.2").help("Followers").foregroundStyle(.secondary)
        case "private": Image(systemName: "lock").help("Only me").foregroundStyle(.secondary)
        case "org": Image(systemName: "building.2").help("Organization").foregroundStyle(.secondary)
        default: EmptyView()
        }
    }

    @ViewBuilder private var content: some View {
        if let warning = message.contentWarning, !showContent {
            HStack {
                Label(warning, systemImage: "exclamationmark.bubble")
                Button("Show") { showContent = true }.accessibilityIdentifier("show-content-warning")
            }
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        } else {
            MarkdownText(message.content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture(count: 2) { actions.openThread(message) }
        }
    }

    private func quoted(_ subject: MessageItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if subject.deleted {
                Text("The quoted message was deleted.").italic().foregroundStyle(.secondary)
            } else {
                Text("\(subject.author?.displayName ?? "") @\(subject.author?.handle ?? "")").font(.caption.weight(.semibold))
                MarkdownText(subject.content).font(.callout)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        .onTapGesture { actions.openThread(subject) }
    }

    private var tagRow: some View {
        HStack {
            ForEach(message.tags, id: \.tag) { tag in
                Button("#\(tag.display)") { actions.openTag(tag.tag) }.buttonStyle(.link).font(.caption)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 18) {
            Button { actions.reply(message) } label: {
                Label("\(message.counts.replies)", systemImage: "arrowshape.turn.up.left")
            }
            .help("Reply")
            .disabled(!session.can(\.reply))
            .accessibilityIdentifier("reply")

            Button { Task { await toggleDig() } } label: {
                Label("\(message.counts.digs)", systemImage: message.viewer.dug ? "hand.thumbsup.fill" : "hand.thumbsup")
            }
            .help(message.viewer.dug ? "Take back your dig" : "I Dig!")
            .accessibilityIdentifier("dig")
            .accessibilityValue(message.viewer.dug ? "dug" : "not dug")

            Menu {
                Button(message.viewer.pushed ? "Unpush" : "Push") { Task { await togglePush() } }
                    .accessibilityIdentifier("push-toggle")
                Button("Push & Comment…") { actions.quote(message) }
            } label: {
                Label("\(message.counts.pushes)", systemImage: message.viewer.pushed ? "arrow.2.squarepath" : "arrow.2.squarepath")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!message.isPublic)
            .help(message.isPublic ? "Push" : "Only public messages can be pushed")
            .accessibilityIdentifier("push-menu")

            Button { Task { await toggleBookmark() } } label: {
                Image(systemName: message.viewer.bookmarked ? "bookmark.fill" : "bookmark")
            }
            .help(message.viewer.bookmarked ? "Remove bookmark" : "Bookmark")
            .accessibilityIdentifier("bookmark")
            .accessibilityValue(message.viewer.bookmarked ? "bookmarked" : "not bookmarked")
            Spacer()
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private var moreMenu: some View {
        Menu {
            Button("Open Thread") { actions.openThread(message) }
            Button("Send to…") { actions.sendTo(message) }.accessibilityIdentifier("message-send-to")
            Button("Copy Link") { copy("https://interlinedlist.com\(message.route)") }
            if message.isPublic {
                Button("Copy Embed Code") { copy(Self.embedCode(for: message)) }
            }
            Divider()
            if isMine {
                Button("Edit…") { actions.edit(message) }.accessibilityIdentifier("edit-message")
                Button("Delete…", role: .destructive) { confirmDelete = true }.accessibilityIdentifier("delete-message")
            } else {
                Button("Report…") { actions.report(message) }.accessibilityIdentifier("report-message")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More actions")
        .accessibilityIdentifier("message-more")
    }

    /// The website's embed snippet (Links and embeds guide).
    static func embedCode(for message: MessageItem) -> String {
        let url = "https://interlinedlist.com\(message.route)"
        return """
        <blockquote class="interlinedlist-embed" data-id="\(message.id)" cite="\(url)"><p>\(message.content)</p>&mdash; \(message.author?.displayName ?? "") (@\(message.author?.handle ?? "")) <a href="\(url)">\(url)</a></blockquote>
        <script async src="https://interlinedlist.com/embed/widgets.js" charset="utf-8"></script>
        """
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Actions (optimistic, rolled back on failure)

    private func toggleDig() async {
        var updated = message
        updated.viewer.dug.toggle()
        updated.counts.digs += updated.viewer.dug ? 1 : -1
        actions.changed(updated)
        do {
            let result = try await session.messages.setDig(message.id, updated.viewer.dug)
            updated.viewer.dug = result.dug
            updated.counts.digs = result.digs
            actions.changed(updated)
        } catch {
            actions.changed(message)
            self.error = ILError.from(error)
        }
    }

    private func togglePush() async {
        var updated = message
        updated.viewer.pushed.toggle()
        updated.counts.pushes += updated.viewer.pushed ? 1 : -1
        actions.changed(updated)
        do {
            try await session.messages.setPush(message.id, updated.viewer.pushed)
        } catch {
            actions.changed(message)
            self.error = ILError.from(error)
        }
    }

    private func toggleBookmark() async {
        var updated = message
        updated.viewer.bookmarked.toggle()
        actions.changed(updated)
        do {
            try await session.messages.setBookmark(message.id, updated.viewer.bookmarked)
        } catch {
            actions.changed(message)
            self.error = ILError.from(error)
        }
    }

    private func delete() async {
        do {
            try await session.messages.delete(message.id)
            actions.deleted(message.id)
        } catch {
            self.error = ILError.from(error)
        }
    }
}
