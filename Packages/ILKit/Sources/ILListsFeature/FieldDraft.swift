import Foundation
import ILCore

/// An editable copy of a field (SPECIFICATION.md 8.4), for the Fields sheet and the New list field builder.
struct FieldDraft: Identifiable, Hashable {
    enum DefaultMode: String, CaseIterable, Identifiable {
        case none, fixed, now, today
        case currentUser = "current_user"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: "No default"
            case .fixed: "Fixed value"
            case .now: "Now"
            case .today: "Today"
            case .currentUser: "Current person"
            }
        }
    }

    static let maxFields = 200

    var id = UUID()
    /// The saved key; nil until the field exists (the key is editable only before the first save).
    var savedKey: String?
    var key: String
    /// True once the person typed a key, so it stops following the label.
    var keyEdited = false
    var label: String { didSet { if savedKey == nil && !keyEdited { key = FieldItem.key(for: label) } } }
    var type: String
    var options: [FieldItem.Option]
    var required = false
    var hidden = false
    var placeholder = ""
    var helpText = ""
    var defaultMode: DefaultMode = .none
    var defaultValue: JSONValue?
    var validation: [String: JSONValue] = [:]
    var visibility: RuleGroup?

    init(label: String = "", type: String = "text") {
        self.label = label
        key = label.isEmpty ? "" : FieldItem.key(for: label)
        self.type = type
        options = type == "priority" ? FieldEditing.priorityDefaults : []
    }

    init(_ field: FieldItem) {
        savedKey = field.key
        key = field.key
        label = field.label
        type = field.type
        options = field.options
        required = field.required
        hidden = field.hidden
        placeholder = field.placeholder ?? ""
        helpText = field.helpText ?? ""
        if let dynamic = field.defaultDynamic, let mode = DefaultMode(rawValue: dynamic) { defaultMode = mode }
        else if !field.defaultValue.isMissing { defaultMode = .fixed; defaultValue = field.defaultValue }
        validation = field.validation?.objectValue ?? [:]
        visibility = RuleGroup(json: field.visibility)
    }

    var isNew: Bool { savedKey == nil }
    var hasOptions: Bool { ["select", "multiselect", "priority"].contains(type) }

    /// Dynamic defaults the type allows.
    var allowedDefaultModes: [DefaultMode] {
        switch type {
        case "date": [.none, .fixed, .today]
        case "datetime": [.none, .fixed, .now]
        case "user": [.none, .fixed, .currentUser]
        default: [.none, .fixed]
        }
    }

    /// Validation keys that apply to the type.
    var validationKeys: [String] {
        switch type {
        case "number", "currency", "duration": ["min", "max", "integer"] + (type == "currency" ? ["currency"] : [])
        case "rating": ["min", "max"]
        case "text", "textarea", "markdown", "email", "url", "tel": ["min_length", "max_length", "pattern"]
        case "multiselect": ["max_selections"]
        case "user", "image", "file": ["multiple"]
        case "list_ref": ["list_id", "multiple"]
        default: []
        }
    }

    /// The field as the API takes it (`POST …/fields`, list create).
    func json(displayOrder: Int? = nil) -> JSONValue {
        var object: [String: JSONValue] = [
            "key": .string(key), "label": .string(label), "type": .string(type),
            "required": .bool(required), "hidden": .bool(hidden),
        ]
        if let displayOrder { object["display_order"] = .number(Double(displayOrder)) }
        if hasOptions { object["options"] = .array(options.map(Self.optionJSON)) }
        if !placeholder.isEmpty { object["placeholder"] = .string(placeholder) }
        if !helpText.isEmpty { object["help_text"] = .string(helpText) }
        switch defaultMode {
        case .none: break
        case .fixed: if let defaultValue, !defaultValue.isNull { object["default_value"] = defaultValue }
        default: object["default_dynamic"] = .string(defaultMode.rawValue)
        }
        let rules = validation.filter { validationKeys.contains($0.key) && !$0.value.isNull && $0.value != .string("") }
        if !rules.isEmpty { object["validation"] = .object(rules) }
        if let visibility, !visibility.isEmpty { object["visibility"] = visibility.json }
        return .object(object)
    }

    /// The PATCH body for a saved field: only what changed (`visibility: null` clears a rule).
    func changes(from original: FieldItem) -> [String: JSONValue] {
        let new = json().objectValue ?? [:]
        let old = FieldDraft(original).json().objectValue ?? [:]
        var changes: [String: JSONValue] = [:]
        for key in Set(new.keys).union(old.keys) where key != "key" && new[key] != old[key] {
            changes[key] = new[key] ?? (key == "visibility" ? .null : Self.cleared(key))
        }
        return changes
    }

    /// The value that clears a property the draft dropped.
    private static func cleared(_ key: String) -> JSONValue {
        switch key {
        case "options": .array([])
        case "validation": .object([:])
        case "placeholder", "help_text": .string("")
        default: .null
        }
    }

    static func optionJSON(_ option: FieldItem.Option) -> JSONValue {
        var object: [String: JSONValue] = ["value": .string(option.value), "label": .string(option.label)]
        if let color = option.color, !color.isEmpty { object["color"] = .string(color) }
        return .object(object)
    }

    /// Problems to fix before saving, checked locally (8.4).
    func problems(otherKeys: Set<String>, otherFieldKeys: Set<String>) -> [String] {
        var problems: [String] = []
        if label.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Enter a label.") }
        if label.count > 120 { problems.append("Labels can be up to 120 characters.") }
        if !FieldItem.isValidKey(key) { problems.append("Keys start with a letter and use lowercase letters, numbers and underscores (up to 63).") }
        if otherKeys.contains(key) { problems.append("Another field already uses the key “\(key)”.") }
        if hasOptions {
            if options.isEmpty { problems.append("Add at least one option.") }
            let values = options.map(\.value)
            if Set(values).count != values.count { problems.append("Option values must be unique.") }
            if options.contains(where: { $0.value.isEmpty || $0.label.isEmpty }) { problems.append("Every option needs a value and a label.") }
        }
        if let pattern = validation["pattern"]?.stringValue, !pattern.isEmpty, !RowValidator.isValidPattern(pattern) {
            problems.append("The pattern isn't a valid regular expression.")
        }
        if let min = validation["min"].flatMap(RuleEvaluator.number), let max = validation["max"].flatMap(RuleEvaluator.number), min > max {
            problems.append("Minimum is greater than maximum.")
        }
        if let least = validation["min_length"]?.intValue, let most = validation["max_length"]?.intValue, least > most {
            problems.append("Minimum length is greater than maximum length.")
        }
        if let code = validation["currency"]?.stringValue, !code.isEmpty, code.range(of: "^[A-Z]{3}$", options: .regularExpression) == nil {
            problems.append("Use a 3-letter currency code, such as USD.")
        }
        if type == "list_ref", (validation["list_id"]?.stringValue ?? "").isEmpty { problems.append("Choose the list rows link to.") }
        if let visibility {
            problems += visibility.problems(fieldKeys: otherFieldKeys)
            if visibility.depth > RuleGroup.maxDepth { problems.append("Rules can be nested up to \(RuleGroup.maxDepth) levels.") }
        }
        if defaultMode == .fixed, let defaultValue {
            let probe = FieldItem(json())
            if let message = RowValidator.validate([key: defaultValue], fields: [probe], changedKeys: [key])[key] {
                problems.append("Default: \(message)")
            }
        }
        return problems
    }
}
