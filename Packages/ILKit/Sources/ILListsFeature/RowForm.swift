import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// A form over a list's schema (SPECIFICATION.md 8.5): required markers, help text, placeholders, and
/// fields shown or hidden by their "Show this field when…" rule as values change.
struct RowFormFields: View {
    let fields: [FieldItem]
    @Binding var data: [String: JSONValue]
    var problems: [String: String] = [:]
    /// The inspector shows hidden fields too (marked); the Add row form leaves them out.
    var includesHidden = false
    var isEditable = true

    var body: some View {
        ForEach(shownFields) { field in
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(field.label).fontWeight(.medium)
                    if field.required { Text("*").foregroundStyle(.red).accessibilityLabel("required") }
                    if field.hidden { Text("Hidden").font(.caption2).foregroundStyle(.secondary) }
                    Spacer()
                    Text(field.typeName).font(.caption2).foregroundStyle(.tertiary)
                }
                FieldValueEditor(field: field, value: binding(field.key))
                    .disabled(!isEditable)
                if let problem = problems[field.key] {
                    Text(problem).font(.caption).foregroundStyle(.red)
                        .accessibilityIdentifier("row-problem-\(field.key)")
                } else if let help = field.helpText, !help.isEmpty {
                    Text(help).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("row-field-\(field.key)")
        }
    }

    private var shownFields: [FieldItem] {
        fields.filter { !$0.isArchived && (includesHidden || !$0.hidden) && RowValidator.isVisible($0, in: data) }
    }

    private func binding(_ key: String) -> Binding<JSONValue?> {
        Binding(get: { data[key] }, set: { data[key] = JSONValue.present($0) })
    }
}

/// A type-specific value control (8.5 value shapes).
struct FieldValueEditor: View {
    @Environment(Session.self) private var session
    let field: FieldItem
    @Binding var value: JSONValue?
    @State private var importing = false
    @State private var uploading = false
    @State private var uploadError: String?

    var body: some View {
        switch field.type {
        case "textarea", "markdown":
            TextEditor(text: text)
                .font(field.type == "markdown" ? .body.monospaced() : .body)
                .frame(minHeight: 60, maxHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                .accessibilityLabel(field.label)
        case "number", "currency", "duration", "rating" where field.type != "rating":
            HStack {
                TextField(field.placeholder ?? (field.type == "duration" ? "Seconds" : "0"), text: numberText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(field.label)
                if field.type == "currency", let code = field.validation?["currency"]?.stringValue { Text(code).foregroundStyle(.secondary) }
            }
        case "rating":
            let top = field.validation?["max"]?.intValue ?? 5
            HStack(spacing: 2) {
                ForEach(1...max(top, 1), id: \.self) { star in
                    Button {
                        value = .number(Double(star))
                    } label: {
                        Image(systemName: star <= (value?.intValue ?? 0) ? "star.fill" : "star")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                }
                if !value.isMissing {
                    Button("Clear") { value = .none }.buttonStyle(.borderless).controlSize(.small)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(field.label)
            .accessibilityValue("\(value?.intValue ?? 0) of \(top)")
        case "boolean":
            Toggle(field.label, isOn: Binding(get: { value?.boolValue ?? false }, set: { value = .bool($0) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
        case "date", "datetime":
            HStack {
                Toggle("Set", isOn: Binding(get: { !value.isMissing }, set: { value = JSONValue.present($0 ? Self.encodeDate(Date(), field.type) : .null) }))
                    .toggleStyle(.checkbox)
                if !value.isMissing {
                    DatePicker(field.label, selection: Binding(get: { Self.decodeDate(value, field.type) ?? Date() },
                                                               set: { value = Self.encodeDate($0, field.type) }),
                               displayedComponents: field.type == "date" ? [.date] : [.date, .hourAndMinute])
                        .labelsHidden()
                }
            }
        case "select", "priority":
            Picker(field.label, selection: Binding(get: { value?.stringValue ?? "" }, set: { value = JSONValue.present($0.isEmpty ? .null : .string($0)) })) {
                Text("None").tag("")
                ForEach(FieldEditing.options(for: field), id: \.value) { Text($0.label).tag($0.value) }
            }
            .labelsHidden()
        case "multiselect":
            let selected = Set(value?.arrayValue?.compactMap(\.stringValue) ?? [])
            VStack(alignment: .leading, spacing: 2) {
                ForEach(field.options, id: \.value) { option in
                    Toggle(option.label, isOn: Binding(get: { selected.contains(option.value) }, set: { on in
                        var values = field.options.map(\.value).filter { selected.contains($0) }
                        if on { values.append(option.value) } else { values.removeAll { $0 == option.value } }
                        let ordered = field.options.map(\.value).filter { values.contains($0) }
                        value = JSONValue.present(ordered.isEmpty ? .null : .array(ordered.map(JSONValue.string)))
                    }))
                    .toggleStyle(.checkbox)
                }
            }
        case "location":
            HStack {
                TextField("Latitude", text: locationPart("lat")).textFieldStyle(.roundedBorder).frame(width: 90)
                TextField("Longitude", text: locationPart("lng")).textFieldStyle(.roundedBorder).frame(width: 90)
                TextField("Label", text: locationPart("label")).textFieldStyle(.roundedBorder)
            }
        case "user", "list_ref":
            TextField(field.type == "user" ? (field.isMultiple ? "u_…, u_…" : "Person ID (u_…)") : (field.isMultiple ? "r_…, r_…" : "Row ID (r_…)"),
                      text: idsText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(field.label)
        case "image", "file":
            HStack {
                Text(value.map { RuleEvaluator.text($0) } ?? "No \(field.type) chosen").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if uploading { ProgressView().controlSize(.small) }
                Button("Choose…") { importing = true }.disabled(uploading)
                if !value.isMissing { Button("Remove") { value = .none } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: field.type == "image" ? [.image] : [.item]) { result in
                guard case .success(let url) = result else { return }
                Task { await upload(url) }
            }
            if let uploadError { Text(uploadError).font(.caption).foregroundStyle(.red) }
        default:
            TextField(field.placeholder ?? "", text: text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(field.label)
        }
    }

    private var text: Binding<String> {
        Binding(get: { value?.stringValue ?? value.map { RuleEvaluator.text($0) } ?? "" },
                set: { value = JSONValue.present($0.isEmpty ? .null : .string($0)) })
    }

    /// Unparseable text stays a string, so validation can say "Enter a number".
    private var numberText: Binding<String> {
        Binding(get: { value.map { RuleEvaluator.text($0) } ?? "" }, set: { text in
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { value = .none } else if let number = Double(trimmed) { value = .number(number) } else { value = .string(trimmed) }
        })
    }

    private var idsText: Binding<String> {
        Binding(get: {
            (value?.arrayValue ?? value.map { [$0] } ?? []).compactMap(\.stringValue).joined(separator: ", ")
        }, set: { text in
            let ids = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if ids.isEmpty { value = .none } else if field.validation?["multiple"]?.boolValue == true { value = .array(ids.map(JSONValue.string)) }
            else { value = .string(ids[0]) }
        })
    }

    private func locationPart(_ key: String) -> Binding<String> {
        Binding(get: { value?[key].map { RuleEvaluator.text($0) } ?? "" }, set: { text in
            var object = value?.objectValue ?? [:]
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { object.removeValue(forKey: key) } else if key == "label" { object[key] = .string(trimmed) }
            else { object[key] = Double(trimmed).map(JSONValue.number) ?? .string(trimmed) }
            value = JSONValue.present(object.isEmpty ? .null : .object(object))
        })
    }

    private func upload(_ url: URL) async {
        uploading = true
        defer { uploading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let id = try await session.media.upload(data, filename: url.lastPathComponent, contentType: MediaService.contentType(for: url), purpose: "list_cell")
            value = .string(id)
            uploadError = nil
        } catch {
            uploadError = ILError.from(error).message
        }
    }

    static func encodeDate(_ date: Date, _ type: String) -> JSONValue {
        if type == "datetime" { return .string(ISO8601DateFormatter().string(from: date)) }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return .string(formatter.string(from: date))
    }

    static func decodeDate(_ value: JSONValue?, _ type: String) -> Date? {
        guard let text = value?.stringValue else { return nil }
        if type == "datetime" { return ISO8601.date(text) }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }
}

/// **Add row** (⌘↩): a form honouring required, hidden, defaults, help text and visibility rules, with
/// **Add another**. A row added below the selection is created, then moved (`after_id` on create is ignored).
struct AddRowSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let list: ListItem
    /// Insert after this row (the selection), if any.
    let afterRowID: String?
    let onAdded: (RowItem) -> Void

    @State private var data: [String: JSONValue] = [:]
    @State private var problems: [String: String] = [:]
    @State private var addAnother = false
    @State private var action = ActionState()
    @State private var addedCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add Row").font(.title3.bold()).padding()
            Divider()
            if let error = action.error { ErrorBanner(error).padding(.horizontal).padding(.top, 8) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    RowFormFields(fields: list.fields, data: $data, problems: problems)
                }
                .padding()
            }
            .frame(minHeight: 260, maxHeight: 520)
            Divider()
            HStack {
                Toggle("Add another", isOn: $addAnother)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("row-add-another")
                if addedCount > 0 { Text("\(addedCount) added").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("row-form-cancel")
                Button("Add Row") { Task { await submit() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(action.isRunning)
                    .accessibilityIdentifier("row-form-submit")
            }
            .padding()
        }
        .frame(width: 520)
        .onAppear { resetForm() }
        .accessibilityIdentifier("row-form")
    }

    private func resetForm() {
        data = RowValidator.defaults(for: list.fields, userID: session.me.id)
        problems = [:]
    }

    private func submit() async {
        // Values of fields hidden by their rule aren't sent.
        let visible = data.filter { key, _ in list.fields.first { $0.key == key }.map { RowValidator.isVisible($0, in: data) } ?? false }
        problems = RowValidator.validate(visible, fields: list.fields)
        guard problems.isEmpty else { NSSound.beep(); return }
        await action.run {
            var row = try await session.lists.addRow(list.id, data: visible)
            if let afterRowID { row = try await session.lists.moveRow(list.id, rowID: row.id, version: row.version, after: afterRowID) }
            onAdded(row)
            addedCount += 1
            if addAnother { resetForm() } else { dismiss() }
        }
        if let fields = action.error?.fields, !fields.isEmpty { problems = fields }
    }
}
