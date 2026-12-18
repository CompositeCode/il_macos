import ILCore
import ILDesign
import SwiftUI

/// The visual rule builder (SPECIFICATION.md 8.4, 17.3): `{all|any: [...]}` groups with nesting, used for
/// "Show this field when…", view filters and the row filter.
struct RuleGroupBuilder: View {
    @Binding var group: RuleGroup
    /// Fields a rule may reference (same list; for visibility rules, every field but the one being edited).
    let fields: [FieldItem]
    var level = 1
    var path = "0"
    var onRemove: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("Match", selection: $group.mode) {
                    Text(level == 1 ? "All of these rules" : "All of").tag(RuleGroup.Mode.all)
                    Text(level == 1 ? "Any of these rules" : "Any of").tag(RuleGroup.Mode.any)
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("rule-group-mode-\(path)")
                Spacer()
                if let onRemove {
                    Button(role: .destructive, action: onRemove) { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove this group")
                        .accessibilityLabel("Remove group")
                        .accessibilityIdentifier("rule-remove-\(path)")
                }
            }
            if group.items.isEmpty {
                Text(group.mode == .all ? "No rules: everything matches." : "No rules: nothing matches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                switch item {
                case .condition:
                    ConditionRow(condition: conditionBinding(index), fields: fields, path: "\(path).\(index)") {
                        group.remove(item.id)
                    }
                case .group:
                    RuleGroupBuilder(group: groupBinding(index), fields: fields, level: level + 1, path: "\(path).\(index)") {
                        group.remove(item.id)
                    }
                    .padding(.leading, 10)
                    .padding(.vertical, 4)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
                }
            }
            HStack {
                Button {
                    group.addCondition(RuleCondition(field: fields.first?.key ?? "", op: .eq))
                } label: { Label("Add rule", systemImage: "plus") }
                    .disabled(fields.isEmpty || group.items.count >= RuleGroup.maxItems)
                    .accessibilityIdentifier("rule-add-condition-\(path)")
                Button {
                    var nested = RuleGroup(mode: group.mode == .all ? .any : .all)
                    nested.addCondition(RuleCondition(field: fields.first?.key ?? "", op: .eq))
                    group.addGroup(nested, level: level)
                } label: { Label("Add group", systemImage: "plus.square.on.square") }
                    .disabled(fields.isEmpty || level >= RuleGroup.maxDepth)
                    .help(level >= RuleGroup.maxDepth ? "Rules can be nested up to \(RuleGroup.maxDepth) levels." : "Add a nested group")
                    .accessibilityIdentifier("rule-add-group-\(path)")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
    }

    private func conditionBinding(_ index: Int) -> Binding<RuleCondition> {
        Binding {
            guard group.items.indices.contains(index), case .condition(let condition) = group.items[index] else {
                return RuleCondition(field: fields.first?.key ?? "")
            }
            return condition
        } set: { newValue in
            guard group.items.indices.contains(index) else { return }
            group.items[index] = .condition(newValue)
        }
    }

    private func groupBinding(_ index: Int) -> Binding<RuleGroup> {
        Binding {
            guard group.items.indices.contains(index), case .group(let nested) = group.items[index] else { return RuleGroup() }
            return nested
        } set: { newValue in
            guard group.items.indices.contains(index) else { return }
            group.items[index] = .group(newValue)
        }
    }
}

/// One rule: field, operator and value (a type-aware value control).
private struct ConditionRow: View {
    @Binding var condition: RuleCondition
    let fields: [FieldItem]
    let path: String
    let onRemove: () -> Void

    private var field: FieldItem? { fields.first { $0.key == condition.field } }

    var body: some View {
        HStack(spacing: 6) {
            Picker("Field", selection: $condition.field) {
                ForEach(fields) { Text($0.label).tag($0.key) }
                if field == nil { Text("Choose a field").tag(condition.field) }
            }
            .labelsHidden()
            .frame(width: 140)
            .accessibilityIdentifier("rule-field-\(path)")
            Picker("Operator", selection: $condition.op) {
                ForEach(RuleOperator.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 140)
            .accessibilityIdentifier("rule-op-\(path)")
            if condition.op.needsValue {
                valueEditor.frame(minWidth: 120)
            } else {
                Spacer(minLength: 120)
            }
            Button(role: .destructive, action: onRemove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove rule")
                .accessibilityIdentifier("rule-remove-\(path)")
        }
        .onChange(of: condition.field) { condition.value = nil }
    }

    @ViewBuilder private var valueEditor: some View {
        if let field, field.hasOptions || field.type == "priority", !condition.op.takesList {
            Picker("Value", selection: Binding(get: { condition.value?.stringValue ?? "" }, set: { condition.value = .string($0) })) {
                Text("—").tag("")
                ForEach(FieldEditing.options(for: field), id: \.value) { Text($0.label).tag($0.value) }
            }
            .labelsHidden()
            .accessibilityIdentifier("rule-value-\(path)")
        } else if field?.type == "boolean" {
            Picker("Value", selection: Binding(get: { condition.value?.boolValue ?? true }, set: { condition.value = .bool($0) })) {
                Text("Checked").tag(true)
                Text("Unchecked").tag(false)
            }
            .labelsHidden()
            .accessibilityIdentifier("rule-value-\(path)")
        } else {
            TextField(condition.op.takesList ? "Values, comma-separated" : "Value", text: Binding {
                if condition.op.takesList { return (condition.value?.arrayValue ?? []).map { RuleEvaluator.text($0) }.joined(separator: ", ") }
                return condition.value.map { RuleEvaluator.text($0) } ?? ""
            } set: { text in
                let numeric = ["number", "currency", "rating", "duration"].contains(field?.type ?? "")
                func parse(_ part: String) -> JSONValue {
                    let trimmed = part.trimmingCharacters(in: .whitespaces)
                    if numeric, let number = Double(trimmed) { return .number(number) }
                    return .string(trimmed)
                }
                condition.value = condition.op.takesList
                    ? .array(text.split(separator: ",").map { parse(String($0)) })
                    : parse(text)
            })
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("rule-value-\(path)")
        }
    }
}

/// Shared helpers for editing field values.
enum FieldEditing {
    static let priorityDefaults: [FieldItem.Option] = [
        .init(value: "low", label: "Low", color: nil), .init(value: "medium", label: "Medium", color: nil),
        .init(value: "high", label: "High", color: nil), .init(value: "urgent", label: "Urgent", color: nil),
    ]

    static func options(for field: FieldItem) -> [FieldItem.Option] {
        field.type == "priority" && field.options.isEmpty ? priorityDefaults : field.options
    }

    /// A short, human-readable value (cards, kanban, calendar, tree, history).
    static func display(_ value: JSONValue?, _ field: FieldItem?) -> String {
        guard let value, !value.isNull else { return "" }
        if let field, field.hasOptions {
            let labels = options(for: field)
            let values = value.arrayValue?.compactMap(\.stringValue) ?? value.stringValue.map { [$0] } ?? []
            return values.map { v in labels.first { $0.value == v }?.label ?? v }.joined(separator: ", ")
        }
        switch (field?.type, value) {
        case ("boolean", .bool(let b)): return b ? "Yes" : "No"
        case ("rating", .number(let n)): return String(repeating: "★", count: max(0, min(Int(n), 10)))
        case ("location", _): return value["label"]?.stringValue ?? "\(RuleEvaluator.text(value["lat"])), \(RuleEvaluator.text(value["lng"]))"
        default: return RuleEvaluator.text(value)
        }
    }
}
