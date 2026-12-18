import ILCore
import ILDesign
import SwiftUI

/// A sheet frame shared by the small list sheets: title, error, content and Cancel / primary action.
struct ListSheetFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String
    let state: ActionState
    let isValid: Bool
    let identifier: String
    let perform: @MainActor () async throws -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title3.bold()).padding()
            Divider()
            if let error = state.error { ErrorBanner(error).padding(.horizontal).padding(.top, 8) }
            Form { content }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) {
                    Task {
                        await state.run { try await perform() }
                        if state.error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid || state.isRunning)
                .accessibilityIdentifier("\(identifier)-submit")
            }
            .padding()
        }
        .frame(width: 480)
        .accessibilityIdentifier(identifier)
    }
}

/// Settings… (8.3): title, description, folder, parent and visibility (`PATCH /v1/lists/{id}`).
struct ListSettingsSheet: View {
    @Environment(Session.self) private var session
    let list: ListItem
    let onSaved: () -> Void
    @State private var title: String
    @State private var description: String
    @State private var visibility: String
    @State private var folderID: String?
    @State private var parentID: String?
    @State private var folders: [ListFolderItem] = []
    @State private var lists: [ListItem] = []
    @State private var state = ActionState()

    init(list: ListItem, onSaved: @escaping () -> Void) {
        self.list = list
        self.onSaved = onSaved
        _title = State(initialValue: list.title)
        _description = State(initialValue: list.description ?? "")
        _visibility = State(initialValue: list.visibility)
        _folderID = State(initialValue: list.folderID)
        _parentID = State(initialValue: list.parentListID)
    }

    var body: some View {
        ListSheetFrame(title: "List Settings", action: "Save", state: state, isValid: !title.trimmingCharacters(in: .whitespaces).isEmpty,
                       identifier: "list-settings-sheet", perform: save) {
            TextField("Title", text: $title).accessibilityIdentifier("list-settings-title")
            TextField("Description", text: $description, axis: .vertical).lineLimit(2...5)
            VisibilityPicker(visibility: $visibility)
            Picker("Folder", selection: $folderID) {
                Text("None").tag(String?.none)
                ForEach(folders) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("Parent list", selection: $parentID) {
                Text("None (top level)").tag(String?.none)
                ForEach(lists.filter { $0.id != list.id }) { Text($0.title).tag(Optional($0.id)) }
            }
            .accessibilityIdentifier("list-settings-parent")
        }
        .task {
            folders = (try? await session.lists.folders()) ?? []
            lists = (try? await session.lists.lists(scope: "mine")) ?? []
        }
    }

    private func save() async throws {
        var changes: [String: JSONValue] = [:]
        if title != list.title { changes["title"] = .string(title) }
        if description != (list.description ?? "") { changes["description"] = .string(description) }
        if visibility != list.visibility { changes["visibility"] = .string(visibility) }
        if !changes.isEmpty { _ = try await session.lists.update(list.id, changes) }
        if folderID != list.folderID { try await session.lists.move(list.id, toFolder: folderID) }
        if parentID != list.parentListID { try await session.lists.setParent(list.id, parentListID: parentID) }
        onSaved()
    }
}

/// Private / Anyone with the link / Public.
struct VisibilityPicker: View {
    @Binding var visibility: String
    var body: some View {
        Picker("Visibility", selection: $visibility) {
            Text("Private").tag("private")
            Text("Anyone with the link").tag("link")
            Text("Public").tag("public")
        }
        .accessibilityIdentifier("visibility-picker")
    }
}

struct DuplicateListSheet: View {
    @Environment(Session.self) private var session
    let list: ListItem
    let onCreated: (ListItem) -> Void
    @State private var title: String
    @State private var includeRows = true
    @State private var state = ActionState()

    init(list: ListItem, onCreated: @escaping (ListItem) -> Void) {
        self.list = list
        self.onCreated = onCreated
        _title = State(initialValue: "\(list.title) copy")
    }

    var body: some View {
        ListSheetFrame(title: "Duplicate List", action: "Duplicate", state: state, isValid: !title.isEmpty, identifier: "duplicate-sheet") {
            onCreated(try await session.lists.duplicate(list.id, title: title, includeRows: includeRows))
        } content: {
            TextField("Title", text: $title).accessibilityIdentifier("duplicate-title")
            Toggle("Include rows", isOn: $includeRows)
            Text("Fields and views are copied. Sharing isn't.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SaveTemplateSheet: View {
    @Environment(Session.self) private var session
    let list: ListItem
    @State private var name: String
    @State private var includeRows = false
    @State private var state = ActionState()

    init(list: ListItem) {
        self.list = list
        _name = State(initialValue: list.title)
    }

    var body: some View {
        ListSheetFrame(title: "Save as Template", action: "Save Template", state: state, isValid: !name.isEmpty, identifier: "template-sheet") {
            try await session.lists.saveAsTemplate(list.id, name: name, includeRows: includeRows)
        } content: {
            TextField("Template name", text: $name).accessibilityIdentifier("template-name")
            Toggle("Include up to 10 sample rows", isOn: $includeRows)
        }
    }
}

struct TransferListSheet: View {
    @Environment(Session.self) private var session
    let list: ListItem
    let onDone: () -> Void
    @State private var handle = ""
    @State private var state = ActionState()

    var body: some View {
        ListSheetFrame(title: "Transfer Ownership", action: "Transfer", state: state,
                       isValid: !handle.trimmingCharacters(in: .whitespaces).isEmpty, identifier: "transfer-sheet") {
            _ = try await session.lists.transfer(list.id, toHandle: handle.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")))
            onDone()
        } content: {
            TextField("New owner's handle", text: $handle).accessibilityIdentifier("transfer-handle")
            Text("You'll stay on the list as a Manager.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Connect lists… (8.7): a labelled link to another list (`POST /v1/list-connections`), and removal.
struct ConnectListsSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let list: ListItem
    @State private var lists: [ListItem] = []
    @State private var connections: [(id: String, from: String, to: String, label: String?)] = []
    @State private var target: String?
    @State private var label = ""
    @State private var state = ActionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Connect Lists").font(.title3.bold()).padding()
            Divider()
            if let error = state.error { ErrorBanner(error).padding(.horizontal).padding(.top, 8) }
            Form {
                Section("Connections") {
                    if connections.isEmpty { Text("No connections yet.").foregroundStyle(.secondary) }
                    ForEach(connections, id: \.id) { connection in
                        HStack {
                            let other = connection.from == list.id ? connection.to : connection.from
                            Text("\(connection.from == list.id ? "→" : "←") \(title(other))")
                            if let label = connection.label { Text(label).foregroundStyle(.secondary) }
                            Spacer()
                            Button("Remove", role: .destructive) {
                                Task { await state.run { try await session.lists.disconnect(connection.id); try await reload() } }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                Section("New connection") {
                    Picker("To", selection: $target) {
                        Text("Choose a list").tag(String?.none)
                        ForEach(lists.filter { $0.id != list.id }) { Text($0.title).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("connect-target")
                    TextField("Label (optional)", text: $label).accessibilityIdentifier("connect-label")
                    Button("Connect") {
                        guard let target else { return }
                        Task { await state.run {
                            try await session.lists.connect(from: list.id, to: target, label: label)
                            label = ""
                            self.target = nil
                            try await reload()
                        } }
                    }
                    .disabled(target == nil)
                    .accessibilityIdentifier("connect-submit")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }.padding()
        }
        .frame(width: 480, height: 460)
        .task { await state.run { lists = try await session.lists.lists(scope: "all"); try await reload() } }
        .accessibilityIdentifier("connect-sheet")
    }

    private func reload() async throws { connections = try await session.lists.connections(list.id) }
    private func title(_ id: String) -> String { lists.first { $0.id == id }?.title ?? id }
}

enum ViewNamePurpose: Identifiable {
    case new(kind: String)
    case rename(ViewItem)
    var id: String {
        switch self {
        case .new(let kind): "new-\(kind)"
        case .rename(let view): "rename-\(view.id)"
        }
    }
}

/// New view (name, personal or shared) or Rename view.
struct ViewNameSheet: View {
    let purpose: ViewNamePurpose
    let canShare: Bool
    let perform: (String, Bool) async -> Void
    @State private var name: String
    @State private var shared = false
    @State private var state = ActionState()

    init(purpose: ViewNamePurpose, canShare: Bool, perform: @escaping (String, Bool) async -> Void) {
        self.purpose = purpose
        self.canShare = canShare
        self.perform = perform
        switch purpose {
        case .new(let kind): _name = State(initialValue: ViewItem.kindName(kind))
        case .rename(let view): _name = State(initialValue: view.name)
        }
    }

    var body: some View {
        let isNew = if case .new = purpose { true } else { false }
        ListSheetFrame(title: isNew ? "New View" : "Rename View", action: isNew ? "Create View" : "Rename", state: state,
                       isValid: !name.trimmingCharacters(in: .whitespaces).isEmpty && name.count <= 80, identifier: "view-name-sheet") {
            await perform(name, shared)
        } content: {
            TextField("Name", text: $name).accessibilityIdentifier("view-name")
            if isNew {
                Toggle("Share with everyone", isOn: $shared).disabled(!canShare)
                Text(shared ? "Everyone with access sees this view." : "Only you see this view.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// New folder / rename folder (names ≤ 80, unique within the parent).
struct FolderNameSheet: View {
    let title: String
    let action: String
    let siblings: [String]
    let perform: (String) async throws -> Void
    @State private var name: String
    @State private var state = ActionState()

    init(title: String, action: String, name: String, siblings: [String], perform: @escaping (String) async throws -> Void) {
        self.title = title
        self.action = action
        self.siblings = siblings
        self.perform = perform
        _name = State(initialValue: name)
    }

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let duplicate = siblings.contains(trimmed)
        ListSheetFrame(title: title, action: action, state: state, isValid: !trimmed.isEmpty && trimmed.count <= 80 && !duplicate,
                       identifier: "folder-name-sheet") {
            try await perform(trimmed)
        } content: {
            TextField("Name", text: $name).accessibilityIdentifier("folder-name")
            if duplicate { Text("There's already a folder with that name here.").font(.caption).foregroundStyle(.red) }
            if trimmed.count > 80 { Text("Folder names can be up to 80 characters.").font(.caption).foregroundStyle(.red) }
        }
    }
}

/// Move a folder under another (or to the top level).
struct MoveFolderSheet: View {
    let folder: ListFolderItem
    let folders: [ListFolderItem]
    let perform: (String?) async throws -> Void
    @State private var parent: String?
    @State private var state = ActionState()

    init(folder: ListFolderItem, folders: [ListFolderItem], perform: @escaping (String?) async throws -> Void) {
        self.folder = folder
        self.folders = folders
        self.perform = perform
        _parent = State(initialValue: folder.parentID)
    }

    var body: some View {
        ListSheetFrame(title: "Move “\(folder.name)”", action: "Move", state: state, isValid: parent != folder.parentID, identifier: "folder-move-sheet") {
            try await perform(parent)
        } content: {
            Picker("Into", selection: $parent) {
                Text("Top level").tag(String?.none)
                ForEach(folders.filter { !descendants.contains($0.id) }) { Text($0.name).tag(Optional($0.id)) }
            }
        }
    }

    /// The folder and everything under it (can't move a folder into itself).
    private var descendants: Set<String> {
        var result: Set<String> = [folder.id]
        var changed = true
        while changed {
            changed = false
            for item in folders where item.parentID.map(result.contains) == true && !result.contains(item.id) {
                result.insert(item.id)
                changed = true
            }
        }
        return result
    }
}
