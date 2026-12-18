import ILCore
import ILDesign
import SwiftUI

/// The Fields window (SPECIFICATION.md 8.4, manager+): reorder, add, edit, archive and restore fields,
/// with **Check rows** before a type change and a read-only JSON schema.
struct FieldsSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let onChange: () -> Void

    @State private var list: ListItem
    @State private var archived: [FieldItem]
    @State private var selection: UUID?
    @State private var drafts: [FieldDraft]
    @State private var check: (key: String, type: String, failing: Int, rows: [String])?
    @State private var action = ActionState()
    @State private var showsSchema = false

    init(list: ListItem, archived: [FieldItem], onChange: @escaping () -> Void) {
        _list = State(initialValue: list)
        _archived = State(initialValue: archived)
        _drafts = State(initialValue: list.fields.map(FieldDraft.init))
        self.onChange = onChange
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Fields of “\(list.title)”").font(.title3.bold())
                Spacer()
                Text("\(list.fields.count) of \(FieldDraft.maxFields)").font(.caption).foregroundStyle(.secondary)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("fields-done")
            }
            .padding()
            Divider()
            if let error = action.error { ErrorBanner(error).padding(.horizontal).padding(.top, 6) }
            HSplitView {
                fieldList.frame(minWidth: 220, idealWidth: 240, maxWidth: 300)
                editor.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
            DisclosureGroup("View JSON schema", isExpanded: $showsSchema) {
                ScrollView {
                    Text(schemaJSON).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .accessibilityIdentifier("fields-schema")
        }
        .frame(width: 820, height: 640)
        .onAppear { selection = drafts.first?.id }
        .accessibilityIdentifier("fields-sheet")
    }

    // MARK: List

    private var fieldList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section("Fields") {
                    ForEach(drafts) { draft in
                        HStack {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                            VStack(alignment: .leading) {
                                Text(draft.label.isEmpty ? "New field" : draft.label)
                                Text(FieldItem.typeNames[draft.type] ?? draft.type).font(.caption).foregroundStyle(.secondary)
                            }
                            if draft.isNew { Spacer(); Text("Unsaved").font(.caption2).foregroundStyle(.orange) }
                        }
                        .tag(draft.id)
                        .accessibilityIdentifier("field-row-\(draft.savedKey ?? "new")")
                    }
                    .onMove { from, to in Task { await reorder(from: from, to: to) } }
                }
                if !archived.isEmpty {
                    Section("Archived (kept 30 days)") {
                        ForEach(archived) { field in
                            HStack {
                                Text(field.label).foregroundStyle(.secondary)
                                Spacer()
                                Button("Restore") { Task { await restore(field) } }
                                    .controlSize(.small)
                                    .accessibilityIdentifier("field-restore-\(field.key)")
                            }
                        }
                    }
                }
            }
            Divider()
            Button {
                var draft = FieldDraft(label: "")
                draft.label = ""
                drafts.append(draft)
                selection = draft.id
            } label: { Label("Add Field", systemImage: "plus") }
                .buttonStyle(.borderless)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(drafts.count >= FieldDraft.maxFields || drafts.contains(where: \.isNew))
                .accessibilityIdentifier("fields-add")
        }
    }

    // MARK: Editor

    @ViewBuilder private var editor: some View {
        if let index = drafts.firstIndex(where: { $0.id == selection }) {
            let draft = drafts[index]
            let original = list.fields.first { $0.key == draft.savedKey }
            let others = drafts.filter { $0.id != draft.id }
            let problems = draft.problems(otherKeys: Set(others.map(\.key)), otherFieldKeys: Set(others.compactMap(\.savedKey)))
            let typeChanged = original.map { $0.type != draft.type } ?? false
            let checked = check.map { $0.key == draft.savedKey && $0.type == draft.type } ?? false
            VStack(spacing: 0) {
                ScrollView {
                    FieldEditorForm(draft: $drafts[index], otherFields: list.fields.filter { $0.key != draft.savedKey },
                                    lists: [])
                        .padding()
                    if typeChanged {
                        typeCheck(draft, original: original!, checked: checked)
                    }
                    if !problems.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(problems, id: \.self) { Text($0) }
                        }
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .accessibilityIdentifier("field-problems")
                    }
                }
                Divider()
                HStack {
                    if let original {
                        Button("Archive Field", role: .destructive) { Task { await archive(original) } }
                            .accessibilityIdentifier("field-archive")
                        Button("Revert") { drafts[index] = FieldDraft(original); check = nil }
                    } else {
                        Button("Discard") { drafts.remove(at: index); selection = drafts.first?.id }
                    }
                    Spacer()
                    if action.isRunning { ProgressView().controlSize(.small) }
                    Button(draft.isNew ? "Add Field" : "Save Changes") { Task { await save(index) } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!problems.isEmpty || action.isRunning || (typeChanged && !checked)
                                  || (original.map { draft.changes(from: $0).isEmpty } ?? false))
                        .help(typeChanged && !checked ? "Check rows before changing the type." : "")
                        .accessibilityIdentifier("field-save")
                }
                .padding()
            }
        } else {
            PlaceholderView("No Field Selected", systemImage: "list.bullet.rectangle", message: "Select a field to edit it, or add one.")
        }
    }

    private func typeCheck(_ draft: FieldDraft, original: FieldItem, checked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Changing \(original.typeName) to \(FieldItem.typeNames[draft.type] ?? draft.type). Stored values aren't rewritten; rows that don't fit the new type will show as invalid.")
                .font(.caption)
            HStack {
                Button("Check Rows") { Task { await checkRows(draft) } }
                    .accessibilityIdentifier("field-check-rows")
                if let check, checked {
                    if check.failing == 0 {
                        Label("Every row fits.", systemImage: "checkmark.circle").foregroundStyle(.green)
                    } else {
                        Label("\(check.failing) row\(check.failing == 1 ? "" : "s") won't fit", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help(check.rows.prefix(20).joined(separator: ", "))
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("field-check-result")
        }
        .padding(10)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal)
    }

    private var schemaJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let schema = JSONValue.array(list.fields.map(\.raw))
        return (try? String(decoding: encoder.encode(schema), as: UTF8.self)) ?? ""
    }

    // MARK: Actions (each refetches the list for its new schema version)

    private func refresh() async throws {
        list = try await session.lists.list(list.id)
        archived = try await session.lists.fields(list.id, includeArchived: true).filter(\.isArchived)
        let selectedKey = drafts.first { $0.id == selection }?.savedKey
        drafts = list.fields.map(FieldDraft.init)
        selection = drafts.first { $0.savedKey == selectedKey }?.id ?? drafts.first?.id
        onChange()
    }

    private func save(_ index: Int) async {
        let draft = drafts[index]
        await action.run {
            if let key = draft.savedKey, let original = list.fields.first(where: { $0.key == key }) {
                _ = try await session.lists.updateField(list.id, key: key, .object(draft.changes(from: original)), schemaETag: list.schemaETag)
            } else {
                let field = try await session.lists.addField(list.id, draft.json(), schemaETag: list.schemaETag)
                drafts[index].savedKey = field.key
            }
            check = nil
            let key = drafts[index].savedKey
            try await refresh()
            selection = drafts.first { $0.savedKey == key }?.id
        }
    }

    private func checkRows(_ draft: FieldDraft) async {
        guard let key = draft.savedKey else { return }
        await action.run {
            let result = try await session.lists.updateField(list.id, key: key, ["type": .string(draft.type)], schemaETag: list.schemaETag, dryRun: true)
            check = (key, draft.type, result.failing, result.rows)
        }
    }

    private func archive(_ field: FieldItem) async {
        await action.run {
            try await session.lists.archiveField(list.id, key: field.key, schemaETag: list.schemaETag)
            try await refresh()
        }
    }

    private func restore(_ field: FieldItem) async {
        await action.run {
            try await session.lists.restoreField(list.id, key: field.key, schemaETag: list.schemaETag)
            try await refresh()
        }
    }

    private func reorder(from: IndexSet, to: Int) async {
        var reordered = drafts.filter { !$0.isNew }
        reordered.move(fromOffsets: from, toOffset: to)
        drafts = reordered + drafts.filter(\.isNew)
        await action.run {
            try await session.lists.reorderFields(list.id, keys: reordered.compactMap(\.savedKey), schemaETag: list.schemaETag)
            try await refresh()
        }
    }
}

/// The per-field editor (8.4): label, key, type, options, required/hidden, placeholder, help, default,
/// validation and "Show this field when…".
struct FieldEditorForm: View {
    @Binding var draft: FieldDraft
    /// Other fields of the list (visibility rules can reference them).
    let otherFields: [FieldItem]
    /// Lists a link-to-row field may target (empty: type the list ID).
    let lists: [ListItem]
    var compact = false

    var body: some View {
        Form {
            TextField("Label", text: $draft.label)
                .accessibilityIdentifier("field-label")
            if draft.isNew {
                TextField("Key", text: Binding(get: { draft.key }, set: { draft.key = $0; draft.keyEdited = true }))
                    .font(.body.monospaced())
                    .accessibilityIdentifier("field-key")
            } else {
                LabeledContent("Key") {
                    Text(draft.key).font(.body.monospaced()).textSelection(.enabled)
                }
                .help("Keys can't change after a field is saved: rows store values by key.")
            }
            Picker("Type", selection: $draft.type) {
                ForEach(FieldItem.types, id: \.self) { Text(FieldItem.typeNames[$0] ?? $0).tag($0) }
            }
            .accessibilityIdentifier("field-type")
            .onChange(of: draft.type) { _, type in
                if type == "priority", draft.options.isEmpty { draft.options = FieldEditing.priorityDefaults }
                if !draft.allowedDefaultModes.contains(draft.defaultMode) { draft.defaultMode = .none }
            }
            if draft.hasOptions { OptionsEditor(options: $draft.options) }
            Toggle("Required", isOn: $draft.required).accessibilityIdentifier("field-required")
            Toggle("Hidden from forms and default views", isOn: $draft.hidden).accessibilityIdentifier("field-hidden")
            if !compact {
                TextField("Placeholder", text: $draft.placeholder)
                TextField("Help text", text: $draft.helpText)
                defaultEditor
                validationEditor
                visibilityEditor
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var defaultEditor: some View {
        Picker("Default", selection: $draft.defaultMode) {
            ForEach(draft.allowedDefaultModes) { Text($0.label).tag($0) }
        }
        .accessibilityIdentifier("field-default-mode")
        if draft.defaultMode == .fixed {
            FieldValueEditor(field: FieldItem(draft.json()), value: $draft.defaultValue)
        }
    }

    @ViewBuilder private var validationEditor: some View {
        let keys = draft.validationKeys
        if !keys.isEmpty {
            Section("Validation") {
                ForEach(keys, id: \.self) { key in
                    switch key {
                    case "integer", "multiple":
                        Toggle(key == "integer" ? "Whole numbers only" : "Allow several values", isOn: Binding(
                            get: { draft.validation[key]?.boolValue ?? false },
                            set: { draft.validation[key] = JSONValue.present($0 ? .bool(true) : .null) }))
                    case "pattern", "currency", "list_id":
                        TextField(["pattern": "Pattern (regular expression)", "currency": "Currency code", "list_id": "Linked list ID"][key]!,
                                  text: Binding(get: { draft.validation[key]?.stringValue ?? "" },
                                                set: { draft.validation[key] = JSONValue.present($0.isEmpty ? .null : .string(key == "currency" ? $0.uppercased() : $0)) }))
                            .font(key == "pattern" ? .body.monospaced() : .body)
                            .accessibilityIdentifier("field-validation-\(key)")
                    default:
                        TextField(["min": "Minimum", "max": "Maximum", "min_length": "Minimum length", "max_length": "Maximum length",
                                   "max_selections": "Most choices"][key] ?? key,
                                  text: Binding(get: { draft.validation[key].map { RuleEvaluator.text($0) } ?? "" },
                                                set: { draft.validation[key] = Double($0).map(JSONValue.number) }))
                            .accessibilityIdentifier("field-validation-\(key)")
                    }
                }
            }
        }
    }

    @ViewBuilder private var visibilityEditor: some View {
        Section("Show this field when…") {
            Toggle("Only show this field when rules match", isOn: Binding(
                get: { draft.visibility != nil },
                set: { draft.visibility = $0 ? RuleGroup(mode: .all, items: otherFields.first.map { [.condition(RuleCondition(field: $0.key))] } ?? []) : nil }))
                .disabled(otherFields.isEmpty)
                .accessibilityIdentifier("field-visibility-toggle")
            if draft.visibility != nil {
                RuleGroupBuilder(group: Binding(get: { draft.visibility ?? RuleGroup() }, set: { draft.visibility = $0 }), fields: otherFields)
                    .accessibilityIdentifier("field-visibility-rule")
                Text("A required field hidden by its rule isn't required.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Options for select / multi select / priority: value, label and colour, reorderable.
private struct OptionsEditor: View {
    @Binding var options: [FieldItem.Option]
    static let colors = ["", "gray", "red", "orange", "yellow", "green", "blue", "purple", "pink"]

    var body: some View {
        Section("Options") {
            List {
                ForEach(options.indices, id: \.self) { index in
                    HStack {
                        TextField("Label", text: Binding(get: { options[index].label }, set: { label in
                            let derived = FieldItem.key(for: options[index].label)
                            if options[index].value.isEmpty || options[index].value == derived { options[index].value = FieldItem.key(for: label) }
                            options[index].label = label
                        }))
                        .accessibilityIdentifier("option-label-\(index)")
                        TextField("Value", text: Binding(get: { options[index].value }, set: { options[index].value = $0 }))
                            .font(.caption.monospaced())
                            .frame(width: 110)
                        Picker("Colour", selection: Binding(get: { options[index].color ?? "" }, set: { options[index].color = $0.isEmpty ? nil : $0 })) {
                            ForEach(Self.colors, id: \.self) { Text($0.isEmpty ? "None" : $0.capitalized).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 90)
                        Button(role: .destructive) { options.remove(at: index) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove option")
                    }
                }
                .onMove { options.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(minHeight: CGFloat(max(options.count, 1)) * 30 + 10, maxHeight: 220)
            Button {
                options.append(.init(value: "option_\(options.count + 1)", label: "Option \(options.count + 1)"))
            } label: { Label("Add Option", systemImage: "plus") }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("option-add")
        }
    }
}
