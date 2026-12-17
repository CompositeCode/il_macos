import AppKit
import ILCore
import ILDesign
import SwiftUI

/// **New Message**: search people you can message, pick one (Start Conversation) or several
/// (Start Group, with an optional name) (SPECIFICATION.md 9.2).
struct NewConversationSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let onStarted: (DMConversation) -> Void
    @State private var query = ""
    @State private var results: [DMPerson] = []
    @State private var selected: [DMPerson] = []
    @State private var groupName = ""
    @State private var searchError: ILError?
    @State private var action = ActionState()

    private var isGroup: Bool { selected.count > 1 }
    private var tooMany: Bool { selected.count + 1 > DMLimits.groupParticipants }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Message").font(.headline)
            if !selected.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(selected) { person in
                            HStack(spacing: 4) {
                                Text(person.name)
                                Button {
                                    selected.removeAll { $0.id == person.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(person.name)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .accessibilityIdentifier("dm-recipient-chip-\(person.handle ?? person.id)")
                        }
                    }
                }
            }
            TextField("Search people you can message", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("dm-recipient-search")
            List(results) { person in
                Button {
                    toggle(person)
                } label: {
                    HStack {
                        AvatarView(name: person.name, size: 26)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(person.name)
                            if let handle = person.handle { Text("@\(handle)").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if selected.contains(where: { $0.id == person.id }) {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel("Selected")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dm-recipient-\(person.handle ?? person.id)")
            }
            .frame(minHeight: 180)
            .overlay {
                if results.isEmpty && searchError == nil {
                    PlaceholderView(query.isEmpty ? "No one to message yet" : "No matches", systemImage: "person.crop.circle.badge.questionmark",
                                    message: "Only people whose settings let you message them appear here.")
                }
            }
            Text("Only people who accept messages from you appear here. A group can have up to \(DMLimits.groupParticipants) people.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if isGroup {
                TextField("Group name (optional)", text: $groupName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("dm-group-name")
            }
            if let error = searchError ?? action.error { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(isGroup ? "Start Group" : "Start Conversation") { Task { await start() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || tooMany || action.isRunning || !session.can(\.sendDm))
                    .accessibilityIdentifier("dm-start")
            }
        }
        .padding(16)
        .frame(width: 440, height: 480)
        .task(id: query) { await search() }
    }

    private func toggle(_ person: DMPerson) {
        if let index = selected.firstIndex(where: { $0.id == person.id }) {
            selected.remove(at: index)
        } else {
            selected.append(person)
        }
    }

    /// Debounced recipient search (`GET /v1/dm/recipients?q=`).
    private func search() async {
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        do {
            results = try await session.directMessages.recipients(matching: query)
            searchError = nil
        } catch {
            searchError = ILError.from(error)
        }
    }

    private func start() async {
        await action.run {
            let started = try await session.directMessages.start(with: selected.map(\.id), title: isGroup ? groupName : nil)
            onStarted(started.conversation)
            dismiss()
        }
    }
}

/// Edit my message within 15 minutes of sending, with a countdown (SPECIFICATION.md 9.3).
struct EditDMSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: ConversationModel
    let message: DMMessage
    @State private var text: String
    @State private var action = ActionState()

    init(model: ConversationModel, message: DMMessage) {
        self.model = model
        self.message = message
        _text = State(initialValue: message.body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit Message").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("dm-edit-text")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let remaining = message.editTimeRemaining(me: model.me, now: context.date) {
                    Text("You can edit this message for another \(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond))).")
                        .accessibilityIdentifier("dm-edit-countdown")
                } else {
                    Text("The 15-minute editing window has closed.").foregroundStyle(.orange)
                        .accessibilityIdentifier("dm-edit-closed")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    Task {
                        await action.run {
                            try await model.edit(message, body: text)
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > DMLimits.length || action.isRunning)
                .accessibilityIdentifier("dm-edit-save")
            }
        }
        .padding(16)
        .frame(width: 440)
    }
}

/// Rename a group (`PATCH /v1/dm/conversations/{id}` title).
struct RenameGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: ConversationModel
    @State private var title = ""
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rename Group").font(.headline)
            TextField("Group name", text: $title)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("dm-rename-field")
            Text("Everyone in the group sees the new name. Leave it empty to show members' names.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Rename") {
                    Task {
                        await action.run {
                            try await model.rename(title)
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.count > 100 || action.isRunning)
                .accessibilityIdentifier("dm-rename-save")
            }
        }
        .padding(16)
        .frame(width: 380)
        .onAppear { title = model.conversation?.title ?? "" }
    }
}

/// Report a conversation with the five DM reasons (SPECIFICATION.md 9.4).
struct DMReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: ConversationModel
    @State private var reason: DMReportReason = .spam
    @State private var detail = ""
    @State private var sent = false
    @State private var action = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report Conversation").font(.headline)
            if sent {
                Text("Thanks. Moderators review every report; you'll get a notification when they act on it.")
                    .accessibilityIdentifier("dm-report-sent")
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else {
                Picker("Reason", selection: $reason) {
                    ForEach(DMReportReason.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("dm-report-reason")
                TextField("Details (optional)", text: $detail, axis: .vertical)
                    .lineLimit(3...6)
                    .accessibilityIdentifier("dm-report-detail")
                Text("Reporting lets InterlinedList moderators read this conversation to review it. Staff access to direct messages is audited.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = action.error { ErrorBanner(error) }
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Report") {
                        Task {
                            await action.run {
                                try await model.report(reason, detail: detail)
                                sent = true
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(detail.count > 2000 || action.isRunning)
                    .accessibilityIdentifier("dm-report-submit")
                }
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

/// Any emoji, typed or picked with the macOS Character Viewer.
struct CustomReactionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (String) -> Void
    @State private var emoji = ""
    @FocusState private var focused: Bool

    private var trimmed: String { emoji.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isValid: Bool {
        !trimmed.isEmpty && trimmed.count <= 8
            && trimmed.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0xFF) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Other Reaction").font(.headline)
            HStack {
                ForEach(quickReactions, id: \.self) { value in
                    Button(value) { pick(value) }.buttonStyle(.borderless).font(.title2)
                }
            }
            HStack {
                TextField("Emoji", text: $emoji)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .focused($focused)
                    .accessibilityIdentifier("dm-custom-reaction")
                Button("Emoji & Symbols") {
                    focused = true
                    NSApp.orderFrontCharacterPalette(nil)
                }
                .help("Open the Character Viewer (⌃⌘Space)")
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("React") { pick(trimmed) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
                    .accessibilityIdentifier("dm-custom-reaction-submit")
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { focused = true }
    }

    private func pick(_ value: String) {
        onPick(value)
        dismiss()
    }
}
