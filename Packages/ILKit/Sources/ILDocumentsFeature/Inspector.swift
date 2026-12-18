import ILCore
import ILDesign
import SwiftUI

/// Comments inspector (SPECIFICATION.md 7.4).
struct CommentsPane: View {
    @Environment(Session.self) private var session
    let documentID: String
    let document: DocumentItem?
    let markdown: String
    let selection: String
    let addRequest: Int
    /// A thread to scroll to and emphasise (a click on its highlight in the editor).
    var focused: String? = nil
    /// Every load, so the editor can highlight the open comments' quotes.
    var onComments: ([DocCommentItem]) -> Void = { _ in }

    @State private var comments: [DocCommentItem] = []
    @State private var showResolved = false
    @State private var action = ActionState()
    @State private var newBody = ""
    @State private var quote = ""
    @State private var replyTo: DocCommentItem?
    @State private var replyBody = ""
    @State private var editing: DocCommentItem?
    @State private var editBody = ""
    @FocusState private var composerFocused: Bool

    private var threads: [DocCommentItem] { comments.filter { $0.parentID == nil } }
    private func replies(_ id: String) -> [DocCommentItem] { comments.filter { $0.parentID == id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Comments").font(.headline)
                Spacer()
                Toggle("Show resolved", isOn: $showResolved)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("comments-show-resolved")
            }
            if let error = action.error { ErrorBanner(error) }
            if document?.canComment == true { composer }
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(threads) { thread in
                        VStack(alignment: .leading, spacing: 6) {
                            commentView(thread)
                            ForEach(replies(thread.id)) { commentView($0).padding(.leading, 16) }
                            if replyTo?.id == thread.id {
                                HStack {
                                    TextField("Reply", text: $replyBody).textFieldStyle(.roundedBorder)
                                        .accessibilityIdentifier("comment-reply-field")
                                    Button("Reply") { Task { await reply(to: thread) } }
                                        .disabled(replyBody.trimmingCharacters(in: .whitespaces).isEmpty)
                                        .accessibilityIdentifier("comment-reply-send")
                                }
                                .padding(.leading, 16)
                            }
                        }
                        .padding(8)
                        .background(.quaternary.opacity(thread.isResolved ? 0.2 : 0.45), in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            if focused == thread.id { RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 2) }
                        }
                        .id(thread.id)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("comment-thread")
                    }
                    if threads.isEmpty {
                        Text(showResolved ? "No comments yet." : "No open comments.").foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: focused) { if let focused { withAnimation { proxy.scrollTo(focused, anchor: .center) } } }
            }
        }
        .padding(10)
        .task(id: showResolved) { await reload() }
        .onChange(of: addRequest) {
            quote = String(selection.prefix(500))
            composerFocused = true
        }
        .accessibilityIdentifier("comments-pane")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !quote.isEmpty {
                HStack(alignment: .top) {
                    Text("“\(quote)”").italic().lineLimit(3).foregroundStyle(.secondary)
                    Spacer()
                    Button { quote = "" } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                        .accessibilityLabel("Remove quote")
                }
                .accessibilityIdentifier("comment-quote")
            }
            TextField("Add a comment", text: $newBody, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .focused($composerFocused)
                .accessibilityIdentifier("comment-field")
            HStack {
                Button("Quote Selection") { quote = String(selection.prefix(500)) }
                    .disabled(selection.isEmpty)
                Spacer()
                Button("Comment") { Task { await add() } }
                    .disabled(newBody.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("comment-send")
            }
        }
    }

    private func commentView(_ comment: DocCommentItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                AvatarView(name: comment.author.displayName, size: 20)
                Text(comment.author.displayName).font(.callout.bold())
                TimeLabel(comment.createdAt).font(.caption).foregroundStyle(.secondary)
                if comment.isEdited { Text("edited").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if comment.isResolved { Text("Resolved").font(.caption).foregroundStyle(.green) }
            }
            if let quote = comment.quote, !quote.isEmpty {
                HStack(spacing: 4) {
                    Text("“\(quote)”").italic().lineLimit(2)
                    if comment.isStale(in: markdown) { Text("(changed)").font(.caption).foregroundStyle(.orange) }
                }
                .foregroundStyle(.secondary)
            }
            if editing?.id == comment.id {
                TextField("Comment", text: $editBody, axis: .vertical).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("comment-edit-field")
                HStack {
                    Button("Cancel") { editing = nil }
                    Button("Save") { Task { await saveEdit(comment) } }.accessibilityIdentifier("comment-edit-save")
                }
            } else {
                MarkdownText(comment.body)
            }
            HStack(spacing: 10) {
                if comment.parentID == nil && document?.canComment == true {
                    Button("Reply") { replyTo = comment; replyBody = "" }.accessibilityIdentifier("comment-reply")
                    Button(comment.isResolved ? "Reopen" : "Resolve") { Task { await resolve(comment) } }
                        .accessibilityIdentifier(comment.isResolved ? "comment-reopen" : "comment-resolve")
                }
                if comment.author.id == session.me.id {
                    Button("Edit") { editing = comment; editBody = comment.body }.accessibilityIdentifier("comment-edit")
                }
                if comment.author.id == session.me.id || document?.canManage == true {
                    Button("Delete", role: .destructive) { Task { await delete(comment) } }.accessibilityIdentifier("comment-delete")
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }

    private func reload() async {
        await action.run {
            comments = try await session.documents.comments(documentID, includeResolved: showResolved)
            onComments(comments)
        }
    }

    private func add() async {
        await action.run {
            _ = try await session.documents.addComment(documentID, body: newBody, quote: quote.isEmpty ? nil : quote)
            newBody = ""
            quote = ""
        }
        await reload()
    }

    private func reply(to thread: DocCommentItem) async {
        await action.run {
            _ = try await session.documents.addComment(documentID, body: replyBody, parentID: thread.id)
            replyTo = nil
            replyBody = ""
        }
        await reload()
    }

    private func saveEdit(_ comment: DocCommentItem) async {
        await action.run {
            _ = try await session.documents.editComment(documentID, commentID: comment.id, body: editBody)
            editing = nil
        }
        await reload()
    }

    private func resolve(_ comment: DocCommentItem) async {
        await action.run { try await session.documents.resolveComment(documentID, commentID: comment.id, resolved: !comment.isResolved) }
        await reload()
    }

    private func delete(_ comment: DocCommentItem) async {
        await action.run { try await session.documents.deleteComment(documentID, commentID: comment.id) }
        await reload()
    }
}

/// Versions inspector (SPECIFICATION.md 7.5).
struct VersionsPane: View {
    @Environment(Session.self) private var session
    let documentID: String
    let canEdit: Bool
    let current: String
    let stamp: Int

    @State private var versions: [DocVersionItem] = []
    @State private var label = ""
    @State private var action = ActionState()
    @State private var viewing: DocVersionItem?
    @State private var restoring: DocVersionItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Versions").font(.headline)
            if let error = action.error { ErrorBanner(error) }
            if canEdit {
                HStack {
                    TextField("Version name", text: $label).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("version-name")
                    Button("Save") {
                        Task {
                            await action.run { _ = try await session.documents.saveVersion(documentID, label: label); label = "" }
                            await reload()
                        }
                    }
                    .accessibilityIdentifier("version-save")
                }
            }
            List(versions) { version in
                HStack {
                    VStack(alignment: .leading) {
                        Text(version.displayName).fontWeight(version.isNamed ? .semibold : .regular)
                        TimeLabel(version.createdAt).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("View") { Task { await view(version) } }
                        .disabled(!version.hasContent)
                        .accessibilityIdentifier("version-view")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("version-\(version.displayName)")
            }
            .listStyle(.plain)
        }
        .padding(10)
        .task(id: stamp) { await reload() }
        .sheet(item: $viewing) { version in
            VersionViewer(version: version, current: current, canRestore: canEdit) {
                viewing = nil
                restoring = version
            }
        }
        .confirmationDialog("Restore “\(restoring?.displayName ?? "")”?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button("Restore This Version") {
                guard let version = restoring else { return }
                Task {
                    await action.run { try await session.documents.restoreVersion(documentID, versionID: version.id) }
                    restoring = nil
                    await reload()
                }
            }
            .accessibilityIdentifier("version-restore-confirm")
        } message: {
            Text("The restore is applied as a new change, so the current text stays in the history.")
        }
        .accessibilityIdentifier("versions-pane")
    }

    private func reload() async {
        await action.run { versions = try await session.documents.versions(documentID) }
    }

    private func view(_ version: DocVersionItem) async {
        await action.run { viewing = try await session.documents.version(documentID, versionID: version.id) }
    }
}

/// A read-only version with a line diff against the current text.
struct VersionViewer: View {
    @Environment(\.dismiss) private var dismiss
    let version: DocVersionItem
    let current: String
    let canRestore: Bool
    let restore: () -> Void
    @State private var showDiff = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(version.displayName).font(.title3.bold())
                TimeLabel(version.createdAt).foregroundStyle(.secondary)
                Spacer()
                Picker("Show", selection: $showDiff) {
                    Text("Version").tag(false)
                    Text("Changes").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .labelsHidden()
            }
            ScrollView {
                if showDiff {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(Self.diff(old: version.markdown ?? "", new: current).enumerated()), id: \.offset) { _, line in
                            Text(line.prefix + line.text)
                                .font(.body.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(line.prefix == "+ " ? Color.green.opacity(0.15) : line.prefix == "- " ? Color.red.opacity(0.15) : .clear)
                        }
                    }
                } else {
                    MarkdownDocumentView(version.markdown ?? "").padding(4)
                }
            }
            .accessibilityIdentifier("version-viewer")
            HStack {
                Text("Changes compare this version with the current text.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if canRestore {
                    Button("Restore This Version…") { restore() }.accessibilityIdentifier("version-restore")
                }
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 460)
    }

    struct Line { var prefix: String; var text: String }

    /// A small line diff (version → current) using the standard library's collection difference.
    static func diff(old: String, new: String) -> [Line] {
        let a = old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        let difference = b.difference(from: a)
        var removed: [Int: String] = [:]
        var inserted: Set<Int> = []
        for change in difference {
            switch change {
            case .remove(let offset, let element, _): removed[offset] = element
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var lines: [Line] = []
        var oldIndex = 0
        for (newIndex, text) in b.enumerated() {
            while removed[oldIndex] != nil { lines.append(Line(prefix: "- ", text: removed[oldIndex]!)); oldIndex += 1 }
            if inserted.contains(newIndex) {
                lines.append(Line(prefix: "+ ", text: text))
            } else {
                lines.append(Line(prefix: "  ", text: text))
                oldIndex += 1
            }
        }
        while oldIndex < a.count { if let text = removed[oldIndex] { lines.append(Line(prefix: "- ", text: text)) }; oldIndex += 1 }
        return lines
    }
}
