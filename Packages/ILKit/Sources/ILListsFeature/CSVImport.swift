import Foundation
import ILCore
import ILDesign
import SwiftUI
import UniformTypeIdentifiers

/// RFC 4180-style CSV/TSV: quoted cells, doubled quotes, CRLF or LF, a trailing newline.
struct DelimitedTable: Equatable {
    var header: [String]
    var rows: [[String]]

    static func parse(_ text: String, separator: Character? = nil) -> DelimitedTable {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let separator = separator ?? guessSeparator(body)
        var records: [[String]] = []
        var record: [String] = []
        var cell = ""
        var quoted = false
        var iterator = Array(body).makeIterator()
        var pending: Character?
        func next() -> Character? {
            if let held = pending { pending = nil; return held }
            return iterator.next()
        }
        while let char = next() {
            if quoted {
                if char == "\"" {
                    if let following = next() {
                        if following == "\"" { cell.append("\"") } else { quoted = false; pending = following }
                    } else {
                        quoted = false
                    }
                } else {
                    cell.append(char)
                }
            } else if char == "\"" && cell.isEmpty {
                quoted = true
            } else if char == separator {
                record.append(cell)
                cell = ""
            } else if char == "\n" || char == "\r\n" || char == "\r" {
                record.append(cell)
                records.append(record)
                record = []
                cell = ""
            } else {
                cell.append(char)
            }
        }
        if !cell.isEmpty || !record.isEmpty {
            record.append(cell)
            records.append(record)
        }
        records = records.filter { !($0.count == 1 && $0[0].isEmpty) }
        guard let header = records.first else { return DelimitedTable(header: [], rows: []) }
        let width = header.count
        let rows = records.dropFirst().map { row in
            row.count >= width ? Array(row.prefix(width)) : row + Array(repeating: "", count: width - row.count)
        }
        return DelimitedTable(header: header.map { $0.trimmingCharacters(in: .whitespaces) }, rows: Array(rows))
    }

    /// Tab when the first line has more tabs than commas.
    static func guessSeparator(_ text: String) -> Character {
        let firstLine = text.prefix { $0 != "\n" && $0 != "\r\n" }
        return firstLine.filter { $0 == "\t" }.count > firstLine.filter { $0 == "," }.count ? "\t" : ","
    }

    /// A field type that fits every non-empty value in a column.
    static func guessType(_ values: [String]) -> String {
        let filled = values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !filled.isEmpty else { return "text" }
        if filled.allSatisfy({ ["true", "false", "yes", "no"].contains($0.lowercased()) }) { return "boolean" }
        if filled.allSatisfy({ Double($0.replacingOccurrences(of: ",", with: "")) != nil }) { return "number" }
        if filled.allSatisfy({ $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }) { return "date" }
        if filled.allSatisfy({ $0.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil }) { return "email" }
        if filled.allSatisfy({ $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }) { return "url" }
        if filled.contains(where: { $0.count > 200 }) { return "textarea" }
        return "text"
    }

    /// A cell as the stored value for a type (what the import will store), or a string that fails validation.
    static func value(_ text: String, type: String) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        switch type {
        case "number", "currency", "rating", "duration":
            return Double(trimmed.replacingOccurrences(of: ",", with: "")).map(JSONValue.number) ?? .string(trimmed)
        case "boolean":
            switch trimmed.lowercased() {
            case "true", "yes", "1": return .bool(true)
            case "false", "no", "0": return .bool(false)
            default: return .string(trimmed)
            }
        default:
            return .string(trimmed)
        }
    }
}

/// One column of an import: include it, and as which field.
struct ImportColumn: Identifiable, Hashable {
    var id: Int
    var header: String
    var include = true
    var label: String
    var type: String
    var key: String { FieldItem.key(for: label) }
}

/// **Import CSV** as a new list (SPECIFICATION.md 8.10): mapping sheet with types, a validation preview of
/// every row, then `POST /v1/lists` with the mapped fields and `POST /v1/lists/{id}/import` with the mapping.
struct ImportCSVSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let fileName: String
    let data: Data
    let folderID: String?
    let onImported: (ListItem) -> Void

    @State private var table = DelimitedTable(header: [], rows: [])
    @State private var columns: [ImportColumn] = []
    @State private var title = ""
    @State private var action = ActionState()
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Import “\(fileName)” as a New List").font(.title3.bold()).padding()
            Divider()
            if let error = action.error { ErrorBanner(error).padding(.horizontal).padding(.top, 8) }
            Form {
                TextField("List title", text: $title).accessibilityIdentifier("import-title")
                Section("Columns → fields") {
                    ForEach($columns) { $column in
                        HStack {
                            Toggle(column.header.isEmpty ? "Column \(column.id + 1)" : column.header, isOn: $column.include)
                                .toggleStyle(.checkbox)
                                .frame(width: 160, alignment: .leading)
                            TextField("Field label", text: $column.label).disabled(!column.include)
                            Picker("Type", selection: $column.type) {
                                ForEach(["text", "textarea", "number", "boolean", "date", "email", "url", "tel"], id: \.self) {
                                    Text(FieldItem.typeNames[$0] ?? $0).tag($0)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 120)
                            .disabled(!column.include)
                        }
                        .accessibilityIdentifier("import-column-\(column.id)")
                    }
                }
                Section("Check") {
                    let problems = self.problems
                    if problems.isEmpty {
                        Label("All \(table.rows.count) rows fit.", systemImage: "checkmark.circle").foregroundStyle(.green)
                            .accessibilityIdentifier("import-valid")
                    } else {
                        Label("\(problems.count) problem\(problems.count == 1 ? "" : "s"). Nothing is imported until every row fits.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        ForEach(problems.prefix(6), id: \.self) { Text($0).font(.caption) }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") { Task { await runImport() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!problems.isEmpty || title.isEmpty || !columns.contains(where: \.include) || action.isRunning || keyClash)
                    .accessibilityIdentifier("import-submit")
            }
            .padding()
        }
        .frame(width: 620, height: 560)
        .onAppear(perform: prepare)
        .accessibilityIdentifier("import-sheet")
    }

    private func prepare() {
        let text = String(decoding: data, as: UTF8.self)
        table = DelimitedTable.parse(text, separator: fileName.lowercased().hasSuffix(".tsv") ? "\t" : nil)
        title = (fileName as NSString).deletingPathExtension
        columns = table.header.enumerated().map { index, header in
            ImportColumn(id: index, header: header, label: header.isEmpty ? "Column \(index + 1)" : header,
                         type: DelimitedTable.guessType(table.rows.map { $0[index] }))
        }
    }

    private var fields: [FieldItem] {
        columns.filter(\.include).enumerated().map { order, column in
            FieldItem(["key": .string(column.key), "label": .string(column.label), "type": .string(column.type), "display_order": .number(Double(order))])
        }
    }

    private var keyClash: Bool {
        let keys = columns.filter(\.include).map(\.key)
        return Set(keys).count != keys.count
    }

    /// All-or-nothing validation preview of every row.
    private var problems: [String] {
        var problems: [String] = []
        if keyClash { problems.append("Two columns map to the same field name.") }
        let fields = self.fields
        for (rowIndex, row) in table.rows.enumerated() {
            var data: [String: JSONValue] = [:]
            for column in columns where column.include {
                data[column.key] = DelimitedTable.value(row[column.id], type: column.type)
            }
            for (key, message) in RowValidator.validate(data, fields: fields).sorted(by: { $0.key < $1.key }) {
                problems.append("Row \(rowIndex + 2), \(fields.first { $0.key == key }?.label ?? key): \(message)")
                if problems.count > 200 { return problems }
            }
        }
        return problems
    }

    private func runImport() async {
        await action.run {
            status = "Creating the list…"
            let fieldsJSON = fields.map(\.raw)
            let list = try await session.lists.create(title: title, description: nil, visibility: "private", folderID: folderID,
                                                      parentListID: nil, fields: fieldsJSON)
            status = "Uploading…"
            let contentType = fileName.lowercased().hasSuffix(".tsv") ? "text/tab-separated-values" : "text/csv"
            let mediaID = try await session.media.upload(data, filename: fileName, contentType: contentType, purpose: "import")
            status = "Importing rows…"
            var mapping: [String: String] = [:]
            for column in columns where column.include { mapping[column.header] = column.key }
            let importID = try await session.lists.importRows(list.id, mediaID: mediaID, mapping: mapping)
            if !importID.isEmpty {
                _ = try await JobRunner(session: session).follow(importID, kind: .import, title: "Import of \(title)")
            }
            status = nil
            onImported(list)
            dismiss()
        }
        if action.error != nil { status = nil }
    }
}
