import ILCore
import ILDesign
import ILGrid
import SwiftUI

/// **Resolve edit conflict** (SPECIFICATION.md 8.5): for each field changed on both sides, Keep mine,
/// Take theirs, or Merge (text fields get an editor seeded with both values).
struct ConflictSheet: View {
    @Environment(\.dismiss) private var dismiss
    let conflict: RowEditConflict
    let fields: [FieldItem]
    let resolve: ([String: GridConflictChoice]) -> Void

    enum Choice: String, CaseIterable { case mine, theirs, merge }

    @State private var choices: [String: Choice] = [:]
    @State private var merged: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Resolve Edit Conflict").font(.title3.bold())
                Text("Someone else changed this row while you were editing. Choose what to keep for each field.")
                    .foregroundStyle(.secondary)
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(conflict.conflicts, id: \.key) { item in fieldRow(item) }
                    let others = conflict.attempted.keys.filter { key in !conflict.conflicts.contains { $0.key == key } }.sorted()
                    if !others.isEmpty {
                        Text("Your other changes (\(others.compactMap { key in fields.first { $0.key == key }?.label ?? key }.joined(separator: ", "))) will be saved too.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            .frame(minHeight: 160, maxHeight: 480)
            Divider()
            HStack {
                Button("Take All Theirs") {
                    for item in conflict.conflicts { choices[item.key] = .theirs }
                }
                .accessibilityIdentifier("conflict-take-all-theirs")
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    resolve(resultingChoices)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("conflict-apply")
            }
            .padding()
        }
        .frame(width: 560)
        .onAppear {
            for item in conflict.conflicts {
                choices[item.key] = .mine
                merged[item.key] = mergeSeed(item)
            }
        }
        .accessibilityIdentifier("conflict-sheet")
    }

    private func fieldRow(_ item: RowConflictItem) -> some View {
        let field = fields.first { $0.key == item.key }
        let isText = ["text", "textarea", "markdown"].contains(field?.type ?? "text")
        return VStack(alignment: .leading, spacing: 6) {
            Text(field?.label ?? item.key).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Was").foregroundStyle(.secondary)
                    Text(FieldEditing.display(item.base, field).nonEmpty ?? "(empty)").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Yours").foregroundStyle(.secondary)
                    Text(FieldEditing.display(item.mine, field).nonEmpty ?? "(empty)")
                        .accessibilityIdentifier("conflict-mine-\(item.key)")
                }
                GridRow {
                    Text("Theirs").foregroundStyle(.secondary)
                    Text(FieldEditing.display(item.theirs, field).nonEmpty ?? "(empty)")
                        .accessibilityIdentifier("conflict-theirs-\(item.key)")
                }
            }
            Picker("Keep", selection: Binding(get: { choices[item.key] ?? .mine }, set: { choices[item.key] = $0 })) {
                Text("Keep mine").tag(Choice.mine)
                Text("Take theirs").tag(Choice.theirs)
                if isText { Text("Merge").tag(Choice.merge) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("conflict-choice-\(item.key)")
            if choices[item.key] == .merge {
                TextEditor(text: Binding(get: { merged[item.key] ?? "" }, set: { merged[item.key] = $0 }))
                    .frame(minHeight: 60)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                    .accessibilityIdentifier("conflict-merge-\(item.key)")
            }
        }
    }

    /// For text, the merge editor starts with both versions (theirs first) unless one contains the other.
    private func mergeSeed(_ item: RowConflictItem) -> String {
        let mine = item.mine?.stringValue ?? "", theirs = item.theirs?.stringValue ?? ""
        if mine.contains(theirs) { return mine }
        if theirs.contains(mine) { return theirs }
        return theirs + "\n" + mine
    }

    var resultingChoices: [String: GridConflictChoice] {
        Self.choices(from: choices, merged: merged)
    }

    static func choices(from picks: [String: Choice], merged: [String: String]) -> [String: GridConflictChoice] {
        picks.reduce(into: [:]) { result, pick in
            switch pick.value {
            case .mine: result[pick.key] = .keepMine
            case .theirs: result[pick.key] = .takeTheirs
            case .merge: result[pick.key] = .merged(.string(merged[pick.key] ?? ""))
            }
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
