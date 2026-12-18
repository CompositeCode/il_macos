import ILCore
import ILDesign
import SwiftUI

/// Composer for posts, replies and quotes ("Push & Comment") (SPECIFICATION.md 6.2).
public struct ComposerView: View {
    public enum Mode: Equatable {
        case post
        case reply(MessageItem)
        case quote(MessageItem)
        case draft(MessageItem)
    }

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    let onPosted: (MessageItem) -> Void

    @State private var content = ""
    @State private var visibility = "public"
    @State private var orgID: String?
    @State private var showOptions = false
    @State private var extraTags = ""
    @State private var contentWarning = ""
    @State private var schedule = false
    @State private var scheduledAt = Date.now.addingTimeInterval(3600)
    @State private var draftID: String?
    @State private var request = ComposeRequest(content: "")
    @State private var action = ActionState()
    @State private var attachments = AttachmentModel()
    @State private var crossPost = CrossPostModel()
    @State private var threadParts: [String] = []
    @State private var pickingFiles = false
    @State private var series: SeriesSheet.Kind?
    @State private var seriesDone: String?

    let defaultOrgID: String?

    public init(mode: Mode = .post, defaultOrgID: String? = nil, onPosted: @escaping (MessageItem) -> Void = { _ in }) {
        self.mode = mode
        self.defaultOrgID = defaultOrgID
        self.onPosted = onPosted
    }

    private var limit: Int { session.settings?.resolved.messageSoftLimit ?? 666 }
    private var isReply: Bool { if case .reply = mode { true } else { false } }
    private var tooLong: Bool { content.count > limit }
    private var canPost: Bool {
        (!content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.items.isEmpty)
            && (!tooLong || !threadParts.isEmpty) && !action.isRunning && attachments.allReady
            && session.can(isReply ? \.reply : \.postMessage)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            context
            if !session.me.emailVerified {
                Label("Verify your email address before posting, replying, pushing or quoting.", systemImage: "envelope.badge")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("verify-email-prompt")
            }
            TextEditor(text: $content)
                .font(.body)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("composer-text")
                .onDropFiles { attachments.add(urls: $0, session: session) }
            if !attachments.items.isEmpty { AttachmentStrip(model: attachments) }
            if let message = attachments.error { Text(message).font(.caption).foregroundStyle(.orange) }
            if !threadParts.isEmpty {
                Label("Posts as a thread of \(threadParts.count) messages", systemImage: "text.line.first.and.arrowtriangle.forward")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("thread-mode")
            }
            HStack {
                Button { pickingFiles = true } label: { Image(systemName: "photo.on.rectangle") }
                    .buttonStyle(.borderless)
                    .help("Add images or a video")
                    .disabled(!session.can(\.uploadMedia))
                    .accessibilityIdentifier("composer-attach")
                visibilityPicker
                WritingAssistantMenu(content: $content, extraTags: $extraTags, tightestLimit: crossPost.tightestLimit) { parts in
                    threadParts = parts
                    content = parts.joined(separator: "\n\n")
                }
                Button {
                    showOptions.toggle()
                } label: {
                    Label("Options", systemImage: showOptions ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("composer-options")
                Spacer()
                Text(crossPost.tightestLimit.map { "\(content.count) / \(limit) · networks \($0)" } ?? "\(content.count) / \(limit)")
                    .monospacedDigit()
                    .foregroundStyle(tooLong && threadParts.isEmpty ? .red : .secondary)
                    .accessibilityIdentifier("composer-counter")
            }
            if showOptions { options }
            if let error = action.error { ErrorBanner(error) }
            if let seriesDone { Label(seriesDone, systemImage: "checkmark.circle").foregroundStyle(.green).accessibilityIdentifier("series-done") }
            if case .post = mode, session.can(\.useAi) {
                let words = content.split(whereSeparator: \.isWhitespace).count
                HStack {
                    Button("Message Series…") { series = .messages }.accessibilityIdentifier("message-series")
                    Button("Article Series…") { series = .articles }.accessibilityIdentifier("article-series")
                }
                .disabled(words < 10)
                .help(words < 10 ? "Write at least 10 words first." : "Turn this into a series")
            }
            HStack {
                Button("Cancel", role: .cancel) { Task { await saveDraftAndClose() } }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(schedule ? "Schedule" : (isReply ? "Reply" : "Post")) { Task { await post() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canPost)
                    .accessibilityIdentifier("composer-post")
            }
        }
        .padding(16)
        .frame(minWidth: 480)
        .onAppear(perform: prefill)
        .task(id: content) { await autosave() }
        .task { await crossPost.load(session: session) }
        .task(id: "\(content)|\(crossPost.selected)") { await crossPost.refreshSplit(content: content, session: session) }
        .sheet(item: Binding(get: { series.map(SeriesChoice.init) }, set: { series = $0?.kind })) { choice in
            SeriesSheet(kind: choice.kind, topic: content, syndicationAccountIDs: Array(crossPost.selected)) { seriesDone = $0 }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                let granted = urls.filter { $0.startAccessingSecurityScopedResource() }
                attachments.add(urls: urls, session: session)
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { granted.forEach { $0.stopAccessingSecurityScopedResource() } }
            }
        }
    }

    @ViewBuilder private var context: some View {
        switch mode {
        case .reply(let parent):
            Label("Replying to @\(parent.author?.handle ?? "")", systemImage: "arrowshape.turn.up.left").foregroundStyle(.secondary)
            Text(parent.content).lineLimit(3).font(.callout).foregroundStyle(.secondary)
        case .quote(let subject):
            Label("Push & Comment on @\(subject.author?.handle ?? "")", systemImage: "quote.bubble").foregroundStyle(.secondary)
            Text(subject.content).lineLimit(3).font(.callout).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    private var visibilityPicker: some View {
        Picker("Visibility", selection: Binding(
            get: { orgID.map { "org:\($0)" } ?? visibility },
            set: { value in
                if value.hasPrefix("org:") {
                    visibility = "org"
                    orgID = String(value.dropFirst(4))
                } else {
                    visibility = value
                    orgID = nil
                }
            }
        )) {
            Label("Public", systemImage: "globe").tag("public")
            Label("Followers", systemImage: "person.2").tag("followers")
            Label("Only me", systemImage: "lock").tag("private")
            ForEach(session.organizations, id: \.id) { org in
                Label("Organization: \(org.name)", systemImage: "building.2").tag("org:\(org.id)")
            }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(isReply)
        .accessibilityIdentifier("composer-visibility")
    }

    private var options: some View {
        Form {
            if !isReply { CrossPostSection(model: crossPost, isPublic: visibility == "public") }
            TextField("Extra tags (comma-separated, up to 10)", text: $extraTags)
                .accessibilityIdentifier("composer-extra-tags")
            TextField("Content warning (up to 200 characters)", text: $contentWarning)
                .accessibilityIdentifier("composer-content-warning")
            if !isReply {
                Toggle("Schedule", isOn: $schedule).accessibilityIdentifier("composer-schedule")
                if schedule {
                    DatePicker("Publish at", selection: $scheduledAt, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    if let plan = session.plan {
                        Text("Scheduled messages waiting: \(plan.usage.scheduledMessages)\(plan.plan == .free ? " of \(plan.freeLimits.scheduledMessages)" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.columns)
    }

    private func prefill() {
        visibility = session.settings?.resolved.defaultVisibility?.rawValue ?? "public"
        if let defaultOrgID {
            // In an organization's feed the composer posts to that organization.
            visibility = "org"
            orgID = defaultOrgID
        }
        switch mode {
        case .reply(let parent):
            visibility = parent.visibility == "org" ? "org" : parent.visibility
            orgID = parent.orgID
        case .draft(let draft):
            content = draft.content
            draftID = draft.id
            contentWarning = draft.contentWarning ?? ""
        default: break
        }
    }

    /// Saves the draft locally-first while typing (2 s idle), as the website does.
    private func autosave() async {
        guard case .post = mode, !content.isEmpty else { return }
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, !action.isRunning else { return }
        if let saved = try? await session.messages.saveDraft(id: draftID, content: content) { draftID = saved.id }
    }

    private func saveDraftAndClose() async {
        if case .post = mode, !content.isEmpty {
            _ = try? await session.messages.saveDraft(id: draftID, content: content)
        }
        dismiss()
    }

    private func post() async {
        await action.run {
            request.content = content
            request.visibility = visibility
            request.orgID = orgID
            request.contentWarning = contentWarning
            request.extraTags = extraTags.split(separator: ",").map(String.init)
            request.scheduledAt = schedule ? scheduledAt : nil
            request.draftID = draftID
            switch mode {
            case .reply(let parent):
                request.kind = .reply
                request.parentID = parent.id
            case .quote(let subject):
                request.kind = .quote
                request.subjectID = subject.id
            default:
                request.kind = .post
            }
            request.mediaIDs = attachments.mediaIDs
            request.syndicationAccountIDs = visibility == "public" ? Array(crossPost.selected) : []
            try await attachments.saveAltText(session: session)
            if threadParts.count > 1 {
                // A numbered thread: the first part, then each part replying to the previous one.
                request.content = threadParts[0]
                var previous = try await session.messages.compose(request)
                onPosted(previous)
                for part in threadParts.dropFirst() {
                    var next = ComposeRequest(content: part)
                    next.kind = .reply
                    next.parentID = previous.id
                    next.visibility = visibility
                    next.orgID = orgID
                    previous = try await session.messages.compose(next)
                }
                dismiss()
                return
            }
            // The same idempotency key is reused if this is retried after a failure.
            let posted = try await session.messages.compose(request)
            onPosted(posted)
            dismiss()
        }
    }
}

/// Edit text, content warning and (narrowing only) visibility (SPECIFICATION.md 6.6).
public struct EditMessageSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let message: MessageItem
    let onSaved: (MessageItem) -> Void
    @State private var content: String
    @State private var contentWarning: String
    @State private var visibility: String
    @State private var action = ActionState()

    public init(message: MessageItem, onSaved: @escaping (MessageItem) -> Void) {
        self.message = message
        self.onSaved = onSaved
        _content = State(initialValue: message.content)
        _contentWarning = State(initialValue: message.contentWarning ?? "")
        _visibility = State(initialValue: message.visibility)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Message").font(.headline)
            TextEditor(text: $content).frame(minHeight: 120).accessibilityIdentifier("edit-text")
            TextField("Content warning", text: $contentWarning)
            Picker("Visibility", selection: $visibility) {
                ForEach(message.narrowerVisibilities, id: \.self) { value in
                    Text(value == "private" ? "Only me" : value.capitalized).tag(value)
                }
            }
            Text("Visibility can only be narrowed after posting.").font(.caption).foregroundStyle(.secondary)
            if let error = action.error { ErrorBanner(error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    Task {
                        await action.run {
                            let saved = try await session.messages.edit(message.id, content: content,
                                                                        contentWarning: contentWarning, visibility: visibility)
                            onSaved(saved)
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(content.isEmpty || action.isRunning)
                .accessibilityIdentifier("edit-save")
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

/// Report a message with a reason and optional details (SPECIFICATION.md 6.5).
public struct ReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let submit: (ReportReason, String) async throws -> Void
    @State private var reason: ReportReason = .spam
    @State private var detail = ""
    @State private var sent = false
    @State private var action = ActionState()

    public init(title: String, submit: @escaping (ReportReason, String) async throws -> Void) {
        self.title = title
        self.submit = submit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if sent {
                Text("Thanks. Moderators review every report; you'll get a notification when they act on it.")
                    .accessibilityIdentifier("report-sent")
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else {
                Picker("Reason", selection: $reason) {
                    ForEach(ReportReason.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("report-reason")
                TextField("Details (optional)", text: $detail, axis: .vertical).lineLimit(3...6)
                Text("The person isn't told who reported them. Reporting again updates your earlier report.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = action.error { ErrorBanner(error) }
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Report") {
                        Task { await action.run { try await submit(reason, detail); sent = true } }
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("report-submit")
                }
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

/// The edit history behind the "edited" badge.
public struct EditHistorySheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let message: MessageItem
    @State private var versions: [MessageService.Edit] = []
    @State private var error: ILError?

    public init(message: MessageItem) { self.message = message }

    public var body: some View {
        VStack(alignment: .leading) {
            Text("Edit History").font(.headline)
            List(versions) { version in
                VStack(alignment: .leading, spacing: 4) {
                    Text(version.id == "current" ? "Current" : (version.editedAt?.formatted() ?? "Earlier"))
                        .font(.caption).foregroundStyle(.secondary)
                    MarkdownText(version.content)
                }
            }
            .frame(minHeight: 200)
            .accessibilityIdentifier("edit-history")
            if let error { ErrorBanner(error) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 460, height: 360)
        .task {
            do { versions = try await session.messages.editHistory(message.id) } catch { self.error = ILError.from(error) }
        }
    }
}

private struct SeriesChoice: Identifiable {
    let kind: SeriesSheet.Kind
    var id: String { kind.rawValue }
}
