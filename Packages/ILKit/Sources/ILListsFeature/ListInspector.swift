import ILCore
import ILDesign
import SwiftUI

/// Inspector (SPECIFICATION.md 8.3, 8.5): the selected row as a form (Details), its comments, and its history
/// with **Restore** for a version.
struct ListInspector: View {
    @Environment(Session.self) private var session
    let model: ListWindowModel
    let row: RowItem?
    let onConflict: (RowEditConflict) -> Void

    enum Tab: String, CaseIterable { case details = "Details", comments = "Comments", history = "History" }
    @State private var tab: Tab = .details

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            .accessibilityIdentifier("inspector-tab")
            Divider()
            if let row, let list = model.list {
                switch tab {
                case .details: RowDetails(model: model, list: list, row: row, onConflict: onConflict).id(row.id + "\(row.version)")
                case .comments: RowComments(list: list, rowID: row.id).id(row.id)
                case .history: RowHistory(model: model, list: list, rowID: row.id).id(row.id + "\(row.version)")
                }
            } else {
                PlaceholderView("No Row Selected", systemImage: "sidebar.right", message: "Select a row to see its details, comments and history.")
            }
        }
        .accessibilityIdentifier("list-inspector")
    }
}

private struct RowDetails: View {
    let model: ListWindowModel
    let list: ListItem
    let row: RowItem
    let onConflict: (RowEditConflict) -> Void
    @State private var data: [String: JSONValue] = [:]
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    RowFormFields(fields: model.fields, data: $data, includesHidden: true, isEditable: list.canEditRows)
                    if let updated = row.updatedAt {
                        Text("Updated \(updated.formatted(date: .abbreviated, time: .shortened)) · version \(row.version)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            if list.canEditRows {
                Divider()
                HStack {
                    Button("Revert") { data = row.data }.disabled(changes.isEmpty)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    Button("Save") { Task { await save() } }
                        .disabled(changes.isEmpty || saving)
                        .keyboardShortcut("s", modifiers: .command)
                        .accessibilityIdentifier("inspector-save")
                }
                .padding(8)
            }
        }
        .onAppear { data = row.data }
        .accessibilityIdentifier("inspector-details")
    }

    private var changes: [String: JSONValue] {
        let keys = Set(data.keys).union(row.data.keys)
        return keys.reduce(into: [:]) { result, key in
            if data[key] != row.data[key] { result[key] = data[key] ?? .null }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        if let conflict = await model.update(row, changes: changes) { onConflict(conflict) }
    }
}

private struct RowComments: View {
    @Environment(Session.self) private var session
    let list: ListItem
    let rowID: String
    @State private var comments: [RowCommentItem] = []
    @State private var draft = ""
    @State private var action = ActionState()

    var body: some View {
        VStack(spacing: 0) {
            if let error = action.error { ErrorBanner(error).padding(8) }
            List {
                if comments.isEmpty { Text("No comments yet.").foregroundStyle(.secondary) }
                ForEach(comments) { comment in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(comment.authorName.isEmpty ? "@\(comment.authorHandle)" : comment.authorName).fontWeight(.medium)
                            TimeLabel(comment.createdAt)
                            Spacer()
                            if comment.authorID == session.me.id || list.canManage {
                                Button(role: .destructive) {
                                    Task { await action.run {
                                        try await session.lists.deleteComment(list.id, rowID: rowID, commentID: comment.id)
                                        comments.removeAll { $0.id == comment.id }
                                    } }
                                } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Delete comment")
                            }
                        }
                        MarkdownText(comment.body)
                    }
                    .accessibilityIdentifier("comment-\(comment.id)")
                }
            }
            if list.canComment {
                Divider()
                HStack(alignment: .bottom) {
                    TextField("Comment (use @handle to mention)", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("comment-field")
                    Button("Send") {
                        let body = draft
                        Task { await action.run {
                            comments.append(try await session.lists.addComment(list.id, rowID: rowID, body: body))
                            draft = ""
                        } }
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("comment-send")
                }
                .padding(8)
            }
        }
        .task { await action.run { comments = try await session.lists.comments(list.id, rowID: rowID) } }
        .accessibilityIdentifier("inspector-comments")
    }
}

private struct RowHistory: View {
    @Environment(Session.self) private var session
    let model: ListWindowModel
    let list: ListItem
    let rowID: String
    @State private var versions: [JSONValue] = []
    @State private var action = ActionState()

    var body: some View {
        VStack(spacing: 0) {
            if let error = action.error { ErrorBanner(error).padding(8) }
            List {
                if versions.isEmpty { Text("No earlier versions.").foregroundStyle(.secondary) }
                ForEach(Array(versions.enumerated()), id: \.offset) { _, entry in
                    let version = entry["version"]?.intValue ?? 0
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Version \(version)").fontWeight(.medium)
                            Text("@\(entry["actor"]?["handle"]?.stringValue ?? "someone")").foregroundStyle(.secondary)
                            Spacer()
                            TimeLabel(ISO8601.date(entry["created_at"]?.stringValue))
                        }
                        ForEach(changedKeys(entry), id: \.self) { key in
                            let field = model.fields.first { $0.key == key }
                            Text("\(field?.label ?? key): \(FieldEditing.display(entry["diff"]?["before"]?[key], field).nonEmpty ?? "—") → \(FieldEditing.display(entry["diff"]?["after"]?[key], field).nonEmpty ?? "—")")
                                .font(.caption)
                        }
                        if list.canEditRows {
                            Button("Restore This Version") {
                                Task { await action.run {
                                    let restored = try await session.lists.restoreRowVersion(list.id, rowID: rowID, version: version)
                                    model.grid?.client.noteVersion(restored.version, of: restored.id)
                                    model.grid?.cache.replace(.init(restored))
                                    model.replaceBoardRow(restored)
                                    versions = try await session.lists.history(list.id, rowID: rowID)
                                } }
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("history-restore-\(version)")
                        }
                    }
                }
            }
        }
        .task { await action.run { versions = try await session.lists.history(list.id, rowID: rowID) } }
        .accessibilityIdentifier("inspector-history")
    }

    private func changedKeys(_ entry: JSONValue) -> [String] {
        let before = entry["diff"]?["before"]?.objectValue ?? [:], after = entry["diff"]?["after"]?.objectValue ?? [:]
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
    }
}
