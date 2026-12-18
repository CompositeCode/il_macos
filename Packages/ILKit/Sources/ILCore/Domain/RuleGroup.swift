import Foundation

/// `JSONValue` is `ExpressibleByNilLiteral` (`nil` → `.null`), so `optional == nil` and `cond ? nil : value`
/// can mean `.null` rather than "absent". These say which is meant.
public extension JSONValue {
    /// Absent for `nil` and `.null`, so assigning it to a dictionary key removes the key.
    static func present(_ value: JSONValue?) -> JSONValue? {
        guard let value, !value.isNull else { return Optional<JSONValue>.none }
        return value
    }
}

public extension Optional where Wrapped == JSONValue {
    /// True only for `.none` (not for `.some(.null)`).
    var isMissing: Bool {
        if case .none = self { return true }
        return false
    }
}

/// RuleGroup operators (`RuleCondition.op`), shared by field visibility rules, view filters and the rows `filter`.
public enum RuleOperator: String, CaseIterable, Sendable, Identifiable {
    case eq, neq, `in`, nin, gt, gte, lt, lte, contains
    case notContains = "not_contains"
    case empty
    case notEmpty = "not_empty"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .eq: "is"
        case .neq: "is not"
        case .in: "is any of"
        case .nin: "is none of"
        case .gt: "is greater than"
        case .gte: "is at least"
        case .lt: "is less than"
        case .lte: "is at most"
        case .contains: "contains"
        case .notContains: "doesn't contain"
        case .empty: "is empty"
        case .notEmpty: "is not empty"
        }
    }

    /// `empty` / `not_empty` ignore `value`.
    public var needsValue: Bool { self != .empty && self != .notEmpty }
    /// `in` / `nin` take an array.
    public var takesList: Bool { self == .in || self == .nin }
}

/// One rule: `{field, op, value?}`.
public struct RuleCondition: Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var field: String
    public var op: RuleOperator
    public var value: JSONValue?

    public init(field: String, op: RuleOperator = .eq, value: JSONValue? = nil) {
        self.field = field
        self.op = op
        self.value = value
    }

    public var json: JSONValue {
        var object: [String: JSONValue] = ["field": .string(field), "op": .string(op.rawValue)]
        if op.needsValue {
            if op.takesList {
                object["value"] = value?.arrayValue.map(JSONValue.array) ?? value.map { .array([$0]) } ?? .array([])
            } else {
                object["value"] = value ?? .string("")
            }
        }
        return .object(object)
    }
}

/// A node of a rule group: a condition or a nested group.
public indirect enum RuleNode: Hashable, Sendable, Identifiable {
    case condition(RuleCondition)
    case group(RuleGroup)

    public var id: UUID {
        switch self {
        case .condition(let condition): condition.id
        case .group(let group): group.id
        }
    }

    public var json: JSONValue {
        switch self {
        case .condition(let condition): condition.json
        case .group(let group): group.json
        }
    }
}

/// `{"all": [...]}` (AND) or `{"any": [...]}` (OR), nested up to 8 levels with at most 50 items per group.
/// The model behind the visual rule builder (SPECIFICATION.md 8.4, 17.3) and its local evaluator.
public struct RuleGroup: Hashable, Sendable, Identifiable {
    public enum Mode: String, CaseIterable, Sendable { case all, any }

    public static let maxDepth = 8
    public static let maxItems = 50

    public var id = UUID()
    public var mode: Mode
    public var items: [RuleNode]

    public init(mode: Mode = .all, items: [RuleNode] = []) {
        self.mode = mode
        self.items = items
    }

    /// Parses a RuleGroup; nil when `json` isn't a group (`null`, a bare condition, or not an object).
    public init?(json: JSONValue?) {
        guard let object = json?.objectValue else { return nil }
        let mode: Mode
        let list: [JSONValue]
        if let all = object["all"]?.arrayValue { mode = .all; list = all }
        else if let any = object["any"]?.arrayValue { mode = .any; list = any }
        else { return nil }
        self.init(mode: mode, items: list.compactMap { item in
            if let group = RuleGroup(json: item) { return .group(group) }
            guard let field = item["field"]?.stringValue, let op = item["op"]?.stringValue.flatMap(RuleOperator.init(rawValue:)) else { return nil }
            return .condition(RuleCondition(field: field, op: op, value: item["value"]))
        })
    }

    public var json: JSONValue { [mode.rawValue: .array(items.map(\.json))] }

    public var isEmpty: Bool { items.isEmpty }

    /// Levels including this one (a flat group is 1).
    public var depth: Int {
        1 + (items.compactMap { if case .group(let group) = $0 { group.depth } else { nil } }.max() ?? 0)
    }

    /// Number of conditions anywhere in the tree.
    public var conditionCount: Int {
        items.reduce(0) { count, item in
            switch item {
            case .condition: count + 1
            case .group(let group): count + group.conditionCount
            }
        }
    }

    // MARK: Editing (the builder's operations)

    public mutating func addCondition(_ condition: RuleCondition) {
        guard items.count < Self.maxItems else { return }
        items.append(.condition(condition))
    }

    /// Adds a nested group; refused when it would exceed `maxDepth` (counting from `level`, 1 = top).
    @discardableResult
    public mutating func addGroup(_ group: RuleGroup = RuleGroup(mode: .any), level: Int = 1) -> Bool {
        guard items.count < Self.maxItems, level + group.depth <= Self.maxDepth else { return false }
        items.append(.group(group))
        return true
    }

    public mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        for index in items.indices {
            if case .group(var group) = items[index] {
                group.remove(id)
                items[index] = .group(group)
            }
        }
    }

    /// Removes conditions whose field no longer exists, and groups left empty by that.
    public func pruned(keeping fieldKeys: Set<String>) -> RuleGroup {
        var copy = self
        copy.items = items.compactMap { item in
            switch item {
            case .condition(let condition):
                return fieldKeys.contains(condition.field) ? item : nil
            case .group(let group):
                let inner = group.pruned(keeping: fieldKeys)
                return inner.isEmpty ? nil : .group(inner)
            }
        }
        return copy
    }

    /// Problems the API would refuse (422), found before sending.
    public func problems(fieldKeys: Set<String>, level: Int = 1) -> [String] {
        var problems: [String] = []
        if level > Self.maxDepth { problems.append("Rules can be nested up to \(Self.maxDepth) levels.") }
        if items.count > Self.maxItems { problems.append("A group can have up to \(Self.maxItems) rules.") }
        for item in items {
            switch item {
            case .condition(let condition):
                if !fieldKeys.contains(condition.field) { problems.append("Choose a field for every rule.") }
                if condition.op.needsValue, condition.value.isMissing || condition.value == .string("") || condition.value == .null {
                    problems.append("Enter a value for “\(condition.op.label)”.")
                }
            case .group(let group):
                problems += group.problems(fieldKeys: fieldKeys, level: level + 1)
            }
        }
        return Array(NSOrderedSet(array: problems)) as? [String] ?? problems
    }

    // MARK: Evaluation (field visibility, local filter preview)

    /// Whether `data` matches. Empty `all` matches every row; empty `any` matches none.
    public func matches(_ data: [String: JSONValue]) -> Bool {
        switch mode {
        case .all: items.allSatisfy { Self.matches($0, data) }
        case .any: items.contains { Self.matches($0, data) }
        }
    }

    static func matches(_ node: RuleNode, _ data: [String: JSONValue]) -> Bool {
        switch node {
        case .group(let group): group.matches(data)
        case .condition(let condition): RuleEvaluator.matches(condition, data[condition.field])
        }
    }
}

/// The operator table from the API contract (`RuleCondition.op`).
public enum RuleEvaluator {
    public static func isEmpty(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .null?: true
        case .string(let text)?: text.isEmpty
        case .array(let items)?: items.isEmpty
        default: false
        }
    }

    public static func matches(_ condition: RuleCondition, _ value: JSONValue?) -> Bool {
        let target = condition.value
        switch condition.op {
        case .empty: return isEmpty(value)
        case .notEmpty: return !isEmpty(value)
        case .eq: return equals(value, target)
        case .neq: return !equals(value, target)
        case .in: return (target?.arrayValue ?? target.map { [$0] } ?? []).contains { equals(value, $0) }
        case .nin: return !(target?.arrayValue ?? target.map { [$0] } ?? []).contains { equals(value, $0) }
        case .contains: return contains(value, target)
        case .notContains: return !contains(value, target)
        case .gt, .gte, .lt, .lte:
            guard let value, !isEmpty(value), let target else { return false }
            let order: ComparisonResult
            if let a = number(value), let b = number(target) {
                order = a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
            } else {
                order = text(value).compare(text(target))
            }
            switch condition.op {
            case .gt: return order == .orderedDescending
            case .gte: return order != .orderedAscending
            case .lt: return order == .orderedAscending
            default: return order != .orderedDescending
            }
        }
    }

    /// Case-insensitive; numbers numerically, booleans exactly; on arrays, "contains this value".
    static func equals(_ value: JSONValue?, _ target: JSONValue?) -> Bool {
        if case .array(let items)? = value { return items.contains { equals($0, target) } }
        switch (value, target) {
        case (.bool(let a)?, .bool(let b)?): return a == b
        case (.bool(let a)?, .string(let b)?): return String(a) == b.lowercased()
        default: break
        }
        if let value, let target, let a = number(value), let b = number(target) { return a == b }
        if isEmpty(value) { return isEmpty(target) }
        return text(value).caseInsensitiveCompare(text(target)) == .orderedSame
    }

    static func contains(_ value: JSONValue?, _ target: JSONValue?) -> Bool {
        if case .array(let items)? = value { return items.contains { equals($0, target) } }
        let needle = text(target)
        guard !needle.isEmpty else { return true }
        return text(value).range(of: needle, options: .caseInsensitive) != nil
    }

    public static func number(_ value: JSONValue) -> Double? {
        switch value {
        case .number(let n): n
        case .string(let s): Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    public static func text(_ value: JSONValue?) -> String {
        switch value {
        case .string(let s)?: s
        case .number(let n)?: n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b)?: String(b)
        case .object(let o)?: o["label"]?.stringValue ?? JSONValue.object(o).jsonString()
        case .array(let a)?: a.map { text($0) }.joined(separator: ", ")
        default: ""
        }
    }
}

/// Local validation before a row is sent (SPECIFICATION.md 8.5): required, types, regex, min/max and
/// conditional visibility. Field key → message, in the same shape as the API's `validation_failed` fields.
public enum RowValidator {
    /// Whether a field shows for this row: no rule, or its rule matches.
    public static func isVisible(_ field: FieldItem, in data: [String: JSONValue]) -> Bool {
        guard let rule = RuleGroup(json: field.visibility) else { return true }
        return rule.matches(data)
    }

    public static func validate(_ data: [String: JSONValue], fields: [FieldItem], changedKeys: Set<String>? = nil) -> [String: String] {
        var problems: [String: String] = [:]
        for field in fields where !field.isArchived {
            if let changedKeys, !changedKeys.contains(field.key) { continue }
            let visible = isVisible(field, in: data)
            let value = data[field.key]
            if RuleEvaluator.isEmpty(value) {
                // A required field hidden by its rule (or hidden from forms) isn't required.
                if field.required, visible, !field.hidden { problems[field.key] = "Required" }
                continue
            }
            if let message = check(value!, field) { problems[field.key] = message }
        }
        return problems
    }

    static func check(_ value: JSONValue, _ field: FieldItem) -> String? {
        let rules = field.validation
        let min = rules?["min"].flatMap(RuleEvaluator.number)
        let max = rules?["max"].flatMap(RuleEvaluator.number)
        switch field.type {
        case "number", "currency", "duration", "rating":
            guard case .number(let n) = value else { return "Enter a number" }
            if rules?["integer"]?.boolValue == true || field.type == "rating" || field.type == "duration", n != n.rounded() {
                return "Enter a whole number"
            }
            if field.type == "duration", n < 0 { return "Enter a duration of 0 or more" }
            if field.type == "rating" {
                let top = max ?? 5, bottom = min ?? 0
                if n < bottom || n > top { return "Enter a rating from \(Int(bottom)) to \(Int(top))" }
                return nil
            }
            if let min, n < min { return "Enter \(RuleEvaluator.text(.number(min))) or more" }
            if let max, n > max { return "Enter \(RuleEvaluator.text(.number(max))) or less" }
        case "boolean":
            guard case .bool = value else { return "Choose yes or no" }
        case "date":
            guard let text = value.stringValue, text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
                  isRealDate(text) else { return "Enter a date (YYYY-MM-DD)" }
        case "datetime":
            guard let text = value.stringValue, ISO8601.date(text) != nil else { return "Enter a date and time" }
        case "email":
            guard let text = value.stringValue, text.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil else {
                return "Enter an email address"
            }
        case "url":
            guard let text = value.stringValue, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false else { return "Enter a web address starting with http:// or https://" }
        case "tel":
            guard let text = value.stringValue, text.range(of: #"^\+?[0-9 ().\-]{3,}$"#, options: .regularExpression) != nil else {
                return "Enter a phone number"
            }
        case "select", "priority":
            guard let text = value.stringValue else { return "Choose an option" }
            let allowed = field.options.isEmpty && field.type == "priority" ? ["low", "medium", "high", "urgent"] : field.options.map(\.value)
            if !allowed.contains(text) { return "Choose one of the options" }
        case "multiselect":
            guard let items = value.arrayValue else { return "Choose options" }
            let values = items.compactMap(\.stringValue)
            if values.count != items.count || !values.allSatisfy({ v in field.options.contains { $0.value == v } }) { return "Choose from the options" }
            if Set(values).count != values.count { return "Choose each option once" }
            if let most = rules?["max_selections"]?.intValue, values.count > most { return "Choose up to \(most)" }
        case "location":
            guard let lat = value["lat"].flatMap(RuleEvaluator.number), let lng = value["lng"].flatMap(RuleEvaluator.number),
                  (-90...90).contains(lat), (-180...180).contains(lng) else { return "Enter a latitude and longitude" }
        case "user", "list_ref", "image", "file":
            let prefix = ["user": "u_", "list_ref": "r_", "image": "md_", "file": "md_"][field.type]!
            let ids = value.arrayValue ?? [value]
            if ids.count > 1, rules?["multiple"]?.boolValue != true { return "Choose one" }
            if !ids.allSatisfy({ $0.stringValue?.hasPrefix(prefix) == true }) { return "Choose a valid item" }
        default:
            guard let text = value.stringValue else { return "Enter text" }
            let limit = rules?["max_length"]?.intValue ?? ["text": 1_000, "textarea": 10_000, "markdown": 100_000][field.type]
            if let limit, text.count > limit { return "Use \(limit) characters or fewer" }
            if let least = rules?["min_length"]?.intValue, text.count < least { return "Use at least \(least) characters" }
            if let pattern = rules?["pattern"]?.stringValue, !pattern.isEmpty {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
                let range = NSRange(text.startIndex..., in: text)
                if regex.firstMatch(in: text, range: range) == nil { return "Doesn't match the expected format" }
            }
        }
        return nil
    }

    static func isRealDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return false }
        var components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        components.calendar = Calendar(identifier: .gregorian)
        return components.isValidDate
    }

    /// Whether a regular expression compiles (the field editor checks `validation.pattern` locally).
    public static func isValidPattern(_ pattern: String) -> Bool {
        (try? NSRegularExpression(pattern: pattern)) != nil
    }

    /// Initial values for a new row: fixed defaults and `now` / `today` / `current_user`.
    public static func defaults(for fields: [FieldItem], userID: String, now: Date = Date(), timeZone: TimeZone = .current) -> [String: JSONValue] {
        var data: [String: JSONValue] = [:]
        for field in fields where !field.isArchived {
            switch field.defaultDynamic {
            case "now": data[field.key] = .string(ISO8601DateFormatter().string(from: now))
            case "today":
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = timeZone
                formatter.dateFormat = "yyyy-MM-dd"
                data[field.key] = .string(formatter.string(from: now))
            case "current_user": data[field.key] = field.isMultiple ? .array([.string(userID)]) : .string(userID)
            default:
                if let value = field.defaultValue { data[field.key] = value }
            }
        }
        return data
    }
}
