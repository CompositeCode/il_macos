import AppKit
import ILCore
import ILDesign
import SwiftUI

/// Emoji offered on hover and in the context menu; any emoji works through **Other Reaction…**.
let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🎉"]

/// Sheets a conversation can present.
enum ConversationSheet: Identifiable {
    case edit(DMMessage), customReaction(DMMessage), rename, report
    var id: String {
        switch self {
        case .edit(let message): "edit-\(message.id)"
        case .customReaction(let message): "react-\(message.id)"
        case .rename: "rename"
        case .report: "report"
        }
    }
}

/// One conversation: header with options, messages (newest at the bottom), typing, Seen and the
/// composer (SPECIFICATION.md 9.3, 9.4).
struct ConversationView: View {
    @Environment(Session.self) private var session
    let conversationID: String
    let openProfile: (String) -> Void
    let onChange: (DMConversation) -> Void
    let onLeft: () -> Void
    @State private var model: ConversationModel?

    var body: some View {
        Group {
            if let model {
                ConversationContent(model: model, openProfile: openProfile, onLeft: onLeft)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: conversationID) {
            let model = ConversationModel(id: conversationID, session: session)
            model.onConversationChange = onChange
            self.model = model
            await model.start()
        }
        .onDisappear { model?.stop() }
    }
}

private struct ConversationContent: View {
    @Environment(Session.self) private var session
    @Bindable var model: ConversationModel
    let openProfile: (String) -> Void
    let onLeft: () -> Void
    @State private var sheet: ConversationSheet?
    @State private var confirmLeave = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messageList
            Divider()
            if model.conversation?.left == true {
                Label("You left this conversation. Start a new message to talk again.", systemImage: "rectangle.portrait.and.arrow.right")
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("dm-left-note")
            } else {
                DMComposer(model: model)
            }
        }
        .task { await model.pollWhileDisconnected() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.catchUp() }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .edit(let message): EditDMSheet(model: model, message: message)
            case .customReaction(let message): CustomReactionSheet { emoji in Task { await model.toggleReaction(emoji, on: message) } }
            case .rename: RenameGroupSheet(model: model)
            case .report: DMReportSheet(model: model)
            }
        }
        .confirmationDialog("Leave this conversation?", isPresented: $confirmLeave) {
            Button("Leave Conversation", role: .destructive) {
                Task {
                    do {
                        try await model.leave()
                        onLeft()
                    } catch {
                        model.error = ILError.from(error)
                    }
                }
            }
            .accessibilityIdentifier("dm-leave-confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It moves to your Trash. Others in the conversation keep their messages.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            StackedAvatars(people: model.conversation?.otherParticipants ?? [])
            VStack(alignment: .leading, spacing: 1) {
                Text(model.conversation?.displayTitle ?? " ")
                    .font(.headline)
                    .accessibilityIdentifier("dm-conversation-title")
                HStack(spacing: 4) {
                    if model.conversation?.isMuted() == true {
                        Image(systemName: "bell.slash").accessibilityLabel("Muted")
                    }
                    Text(subtitle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            optionsMenu
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var subtitle: String {
        guard let conversation = model.conversation else { return "" }
        let handles = conversation.otherParticipants.filter { !$0.left }.compactMap { $0.handle.map { "@\($0)" } }
        return conversation.isGroup ? "\(conversation.participants.filter { !$0.left }.count) people" : handles.joined(separator: ", ")
    }

    private var optionsMenu: some View {
        Menu {
            if model.conversation?.isGroup == true {
                Button("Rename Group…") { sheet = .rename }.accessibilityIdentifier("dm-rename")
            }
            Button(model.conversation?.isMuted() == true ? "Unmute" : "Mute") { Task { await model.toggleMute() } }
                .accessibilityIdentifier("dm-mute")
            Menu("Participants") {
                ForEach(model.conversation?.participants ?? []) { person in
                    Button {
                        if let handle = person.handle { openProfile(handle) }
                    } label: {
                        Text(person.id == model.me ? "\(person.name) (you)" : person.name + (person.left ? " (left)" : ""))
                    }
                    .disabled(person.handle == nil)
                    .accessibilityIdentifier("dm-participant-\(person.handle ?? person.id)")
                }
            }
            .accessibilityIdentifier("dm-participants")
            Divider()
            Button("Report…") { sheet = .report }.accessibilityIdentifier("dm-report")
            Button("Leave Conversation…", role: .destructive) { confirmLeave = true }.accessibilityIdentifier("dm-leave")
        } label: {
            Label("Conversation Options", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.conversation == nil || model.conversation?.left == true)
        .help("Conversation options")
        .accessibilityIdentifier("dm-options")
    }

    // MARK: Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.hasOlder {
                        Button(model.isLoading ? "Loading…" : "Load Earlier Messages") { Task { await model.loadOlder() } }
                            .buttonStyle(.link)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .onAppear { Task { await model.loadOlder() } }
                            .accessibilityIdentifier("dm-load-older")
                    }
                    ForEach(Array(model.messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? model.messages[index - 1] : nil
                        if startsNewDay(message, after: previous) {
                            DayHeader(date: message.createdAt)
                        }
                        let row = DMMessageRow(
                            message: message,
                            isMine: message.senderID == model.me,
                            showSender: previous?.senderID != message.senderID || startsNewDay(message, after: previous),
                            model: model,
                            sheet: $sheet
                        )
                        Group {
                            // Re-render my recent messages so the edit countdown stays current.
                            if message.editTimeRemaining(me: model.me) != nil {
                                TimelineView(.periodic(from: .now, by: 30)) { _ in row }
                            } else {
                                row
                            }
                        }
                        .id(message.id)
                        if message.id == model.lastOwnMessage?.id, model.isLastOwnMessageSeen {
                            Text("Seen")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.trailing, 14)
                                .accessibilityIdentifier("dm-seen")
                        }
                    }
                    if !model.typingNames.isEmpty {
                        Text(typingText)
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.top, 4)
                            .accessibilityIdentifier("dm-typing")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .overlay {
                if model.messages.isEmpty && !model.isLoading {
                    PlaceholderView("No messages yet", systemImage: "bubble.left.and.bubble.right", message: "Say hello.")
                }
            }
            .onChange(of: model.messages.last?.id) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                Task { await model.markRead() }
            }
            .onChange(of: model.typingNames) { _, names in
                if !names.isEmpty { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
        }
    }

    private var typingText: String {
        let names = model.typingNames
        return names.count == 1 ? "\(names[0]) is typing…" : "\(names.joined(separator: ", ")) are typing…"
    }

    private func startsNewDay(_ message: DMMessage, after previous: DMMessage?) -> Bool {
        guard let previous else { return true }
        guard let date = message.createdAt, let earlier = previous.createdAt else { return false }
        return !Calendar.current.isDate(date, inSameDayAs: earlier)
    }
}

private struct DayHeader: View {
    let date: Date?

    var body: some View {
        Text(label)
            .font(.caption)
            .fontWeight(.medium)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private var label: String {
        guard let date else { return "" }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }
}

/// Overlapping avatars for a group, or one for a one-to-one conversation.
struct StackedAvatars: View {
    let people: [DMPerson]
    var size: CGFloat = 30

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if people.count > 1 {
                AvatarView(name: people[1].name, size: size * 0.75).offset(x: size * 0.3, y: size * 0.2)
                AvatarView(name: people[0].name, size: size * 0.75).offset(x: -size * 0.1, y: -size * 0.1)
                    .overlay(Circle().stroke(.background, lineWidth: 1.5).offset(x: -size * 0.1, y: -size * 0.1))
            } else {
                AvatarView(name: people.first?.name ?? "?", size: size)
            }
        }
        .frame(width: size + (people.count > 1 ? size * 0.2 : 0), height: size)
        .accessibilityHidden(true)
    }
}

/// One message bubble with its reply quote, reactions and actions.
struct DMMessageRow: View {
    let message: DMMessage
    let isMine: Bool
    let showSender: Bool
    let model: ConversationModel
    @Binding var sheet: ConversationSheet?
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if isMine { Spacer(minLength: 60) }
            if !isMine {
                if showSender { AvatarView(name: model.name(of: message.senderID), size: 26) } else { Color.clear.frame(width: 26, height: 1) }
            }
            VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                if showSender && !isMine {
                    HStack(spacing: 6) {
                        Text(model.name(of: message.senderID)).font(.caption).fontWeight(.semibold)
                        TimeLabel(message.createdAt).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                ZStack(alignment: isMine ? .topLeading : .topTrailing) {
                    bubble
                    if hovering && !message.deleted { hoverBar.offset(y: -14) }
                }
                if !message.reactions.isEmpty { reactions }
            }
            if !isMine { Spacer(minLength: 60) }
        }
        .padding(.horizontal, 12)
        .padding(.top, showSender ? 6 : 0)
        .onHover { hovering = $0 }
        .contextMenu { if !message.deleted { menuItems } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dm-message-\(message.id)")
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let replyID = message.replyToID {
                quote(model.message(replyID))
            }
            if message.deleted {
                Text("This message was unsent.").italic().foregroundStyle(.secondary)
            } else {
                MarkdownText(message.body)
                    .accessibilityIdentifier("dm-message-body")
            }
            if message.isEdited && !message.deleted {
                Text("Edited").font(.caption2).foregroundStyle(.secondary)
                    .help(message.editedAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    .accessibilityIdentifier("dm-message-edited")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isMine ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .help(message.createdAt?.formatted(date: .complete, time: .shortened) ?? "")
    }

    private func quote(_ quoted: DMMessage?) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color.secondary).frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(quoted.map { model.name(of: $0.senderID) } ?? "Earlier message").font(.caption2).fontWeight(.semibold)
                Text(quoted.map { $0.deleted ? "This message was unsent." : $0.body } ?? "Not loaded")
                    .font(.caption).lineLimit(2).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("dm-message-quote")
    }

    private var reactions: some View {
        HStack(spacing: 4) {
            ForEach(message.reactions) { reaction in
                Button {
                    Task { await model.toggleReaction(reaction.emoji, on: message) }
                } label: {
                    Text("\(reaction.emoji) \(reaction.count)").font(.caption).monospacedDigit()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(reaction.mine ? .accentColor : nil)
                .help(reaction.mine ? "Remove your reaction" : "React with \(reaction.emoji)")
                .accessibilityLabel("\(reaction.emoji), \(reaction.count)")
                .accessibilityValue(reaction.mine ? "yours" : "")
                .accessibilityIdentifier("dm-reaction-\(reaction.emoji)")
            }
        }
    }

    private var hoverBar: some View {
        HStack(spacing: 2) {
            ForEach(quickReactions.prefix(3), id: \.self) { emoji in
                Button(emoji) { Task { await model.toggleReaction(emoji, on: message) } }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("React with \(emoji)")
            }
            Button {
                sheet = .customReaction(message)
            } label: {
                Image(systemName: "face.smiling")
            }
            .buttonStyle(.borderless)
            .help("Other reaction")
            .accessibilityLabel("Other reaction")
            Button {
                model.replyingTo = message
            } label: {
                Image(systemName: "arrowshape.turn.up.left")
            }
            .buttonStyle(.borderless)
            .help("Reply")
            .accessibilityLabel("Reply")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 1)
    }

    @ViewBuilder private var menuItems: some View {
        Button("Reply") { model.replyingTo = message }.accessibilityIdentifier("dm-message-reply")
        Menu("React") {
            ForEach(quickReactions, id: \.self) { emoji in
                let mine = message.reactions.first { $0.emoji == emoji }?.mine == true
                Button(mine ? "\(emoji) (remove)" : emoji) { Task { await model.toggleReaction(emoji, on: message) } }
                    .accessibilityIdentifier("dm-react-\(emoji)")
            }
            Divider()
            Button("Other Reaction…") { sheet = .customReaction(message) }.accessibilityIdentifier("dm-react-other")
        }
        .accessibilityIdentifier("dm-message-react")
        // Edit disappears 15 minutes after sending; the label counts down.
        if let remaining = message.editTimeRemaining(me: model.me) {
            Button("Edit Message (\(Self.countdown(remaining)) left)") { sheet = .edit(message) }
                .help("You can edit this message for another \(Self.countdown(remaining)).")
                .accessibilityIdentifier("dm-message-edit")
        }
        Button("Copy Text") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.body, forType: .string)
        }
        Divider()
        Button("Delete for Me", role: .destructive) { Task { await model.deleteForMe(message) } }
            .help("Moves the message to your Trash. Others keep their copy.")
            .accessibilityIdentifier("dm-message-delete")
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return total >= 60 ? "\(Int((Double(total) / 60).rounded(.up))) min" : "\(total) s"
    }
}
