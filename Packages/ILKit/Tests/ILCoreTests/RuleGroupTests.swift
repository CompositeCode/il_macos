import Foundation
import Testing
@testable import ILCore

/// The RuleGroup model behind the rule builder, its evaluator (the contract's operator table) and local row validation.
struct RuleGroupTests {
    let nested: JSONValue = ["all": [
        ["field": "status", "op": "eq", "value": "done"],
        ["any": [["field": "rating", "op": "gte", "value": 4], ["field": "author", "op": "empty"]]],
    ]]

    @Test func parsesAndWritesTheSameJSON() throws {
        let group = try #require(RuleGroup(json: nested))
        #expect(group.mode == .all)
        #expect(group.items.count == 2)
        #expect(group.depth == 2)
        #expect(group.conditionCount == 3)
        #expect(group.json == nested)
        #expect(RuleGroup(json: ["field": "status", "op": "eq"]) == nil, "a bare condition isn't a group")
        #expect(RuleGroup(json: .null) == nil)
    }

    @Test func conditionJSONShapesValuesByOperator() {
        #expect(RuleCondition(field: "a", op: .empty, value: "x").json == ["field": "a", "op": "empty"], "empty ignores value")
        #expect(RuleCondition(field: "a", op: .in, value: "x").json == ["field": "a", "op": "in", "value": ["x"]], "in takes an array")
        #expect(RuleCondition(field: "a", op: .nin, value: ["x", "y"]).json == ["field": "a", "op": "nin", "value": ["x", "y"]])
    }

    @Test func builderAddsRemovesAndLimitsDepth() throws {
        var group = RuleGroup()
        group.addCondition(RuleCondition(field: "title", op: .contains, value: "engine"))
        var inner = RuleGroup(mode: .any)
        inner.addCondition(RuleCondition(field: "rating", op: .gt, value: 3))
        let added = group.addGroup(inner)
        #expect(added)
        #expect(group.depth == 2)
        let innerID = try #require(group.items.last?.id)
        // Remove a condition inside the nested group.
        guard case .group(let nestedGroup) = group.items[1] else { Issue.record("expected group"); return }
        group.remove(try #require(nestedGroup.items.first?.id))
        guard case .group(let emptied) = group.items[1] else { Issue.record("expected group"); return }
        #expect(emptied.items.isEmpty)
        group.remove(innerID)
        #expect(group.items.count == 1)

        // Nesting stops at 8 levels.
        var deep = RuleGroup()
        for _ in 0..<7 { deep = RuleGroup(mode: .all, items: [.group(deep)]) }
        #expect(deep.depth == 8)
        var top = RuleGroup()
        let tooDeep = top.addGroup(deep, level: 1)
        #expect(!tooDeep, "1 + 8 levels is too deep")
        let atSeven = top.addGroup(RuleGroup(), level: 7)
        #expect(atSeven)
        let atEight = top.addGroup(RuleGroup(), level: 8)
        #expect(!atEight)

        // At most 50 items per group.
        var wide = RuleGroup()
        for index in 0..<60 { wide.addCondition(RuleCondition(field: "f\(index)")) }
        #expect(wide.items.count == RuleGroup.maxItems)
    }

    @Test func prunesUnknownFieldsAndReportsProblems() throws {
        let group = try #require(RuleGroup(json: nested))
        let pruned = group.pruned(keeping: ["status", "author"])
        #expect(pruned.conditionCount == 2)
        let fewer = group.pruned(keeping: ["status"])
        #expect(fewer.items.count == 1, "a group left empty is removed")
        #expect(group.problems(fieldKeys: ["status", "rating", "author"]).isEmpty)
        #expect(!group.problems(fieldKeys: ["status"]).isEmpty)
        let missingValue = RuleGroup(mode: .all, items: [.condition(RuleCondition(field: "status", op: .eq, value: ""))])
        #expect(missingValue.problems(fieldKeys: ["status"]).contains { $0.contains("Enter a value") })
    }

    /// Table-driven from the contract's `RuleCondition.op` description.
    @Test(arguments: [
        (RuleOperator.eq, JSONValue.string("Done"), JSONValue?.some("done"), true),          // case-insensitive
        (.eq, .number(4), .some(.string("4")), true),                                         // numbers numerically
        (.eq, .bool(true), .some(.bool(true)), true),
        (.eq, .array(["a", "b"]), .some("b"), true),                                          // multiselect: contains this value
        (.neq, .string("todo"), .some("done"), true),
        (.in, .string("b"), .some(.array(["a", "b"])), true),
        (.nin, .string("c"), .some(.array(["a", "b"])), true),
        (.gt, .number(10), .some(.number(9)), true),
        (.gt, .string("10"), .some(.number(9)), true),                                        // numeric text compares numerically
        (.lt, .string("2024-01-01"), .some("2024-02-01"), true),                              // ISO dates as text
        (.gte, .number(4), .some(.number(4)), true),
        (.lte, .number(5), .some(.number(4)), false),
        (.contains, .string("Analytical Engine"), .some("engine"), true),
        (.contains, .array(["x", "y"]), .some("y"), true),                                    // array membership
        (.notContains, .string("Babbage"), .some("ada"), true),
        (.empty, .string(""), nil, true),
        (.empty, .array([]), nil, true),
        (.notEmpty, .number(0), nil, true),
        (.gt, .null, .some(.number(1)), false),                                               // empty never compares
    ])
    func operatorTable(op: RuleOperator, value: JSONValue, target: JSONValue?, expected: Bool) {
        #expect(RuleEvaluator.matches(RuleCondition(field: "f", op: op, value: target), value.isNull ? nil : value) == expected)
    }

    @Test func groupsMatchAllOrAny() throws {
        let group = try #require(RuleGroup(json: nested))
        #expect(group.matches(["status": "done", "rating": 5, "author": "Menabrea"]))
        #expect(group.matches(["status": "Done", "rating": 1]), "author empty satisfies the any group")
        #expect(!group.matches(["status": "todo", "rating": 5]))
        #expect(RuleGroup(mode: .all).matches([:]), "empty all matches every row")
        #expect(!RuleGroup(mode: .any).matches([:]), "empty any matches none")
    }

    // MARK: RowValidator

    func field(_ json: JSONValue) -> FieldItem { FieldItem(json) }

    @Test func requiredFieldsHiddenByTheirRuleAreNotRequired() {
        let fields = [
            field(["key": "status", "label": "Status", "type": "select", "options": [["value": "done", "label": "Done"], ["value": "todo", "label": "To do"]]]),
            field(["key": "finished", "label": "Finished", "type": "date", "required": true,
                   "visibility": ["all": [["field": "status", "op": "eq", "value": "done"]]]]),
        ]
        #expect(RowValidator.validate(["status": "todo"], fields: fields).isEmpty)
        #expect(RowValidator.validate(["status": "done"], fields: fields) == ["finished": "Required"])
        #expect(!RowValidator.isVisible(fields[1], in: ["status": "todo"]))
    }

    @Test func typesPatternsAndLimits() {
        let fields = [
            field(["key": "n", "label": "N", "type": "number", "validation": ["min": 1, "max": 10, "integer": true]]),
            field(["key": "code", "label": "Code", "type": "text", "validation": ["pattern": "^[A-Z]{3}$", "max_length": 3]]),
            field(["key": "mail", "label": "Mail", "type": "email"]),
            field(["key": "site", "label": "Site", "type": "url"]),
            field(["key": "day", "label": "Day", "type": "date"]),
            field(["key": "stars", "label": "Stars", "type": "rating"]),
            field(["key": "tags", "label": "Tags", "type": "multiselect", "options": [["value": "a", "label": "A"], ["value": "b", "label": "B"]],
                   "validation": ["max_selections": 1]]),
            field(["key": "where", "label": "Where", "type": "location"]),
            field(["key": "who", "label": "Who", "type": "user"]),
        ]
        let good: [String: JSONValue] = ["n": 5, "code": "ABC", "mail": "ada@example.com", "site": "https://example.com", "day": "2026-02-28",
                                         "stars": 4, "tags": ["a"], "where": ["lat": 51.5, "lng": -0.1], "who": "u_1"]
        #expect(RowValidator.validate(good, fields: fields).isEmpty)
        let bad: [String: JSONValue] = ["n": 2.5, "code": "abc", "mail": "nope", "site": "ftp://x", "day": "2026-02-30",
                                        "stars": 7, "tags": ["a", "b"], "where": ["lat": 99, "lng": 0], "who": "grace"]
        let problems = RowValidator.validate(bad, fields: fields)
        #expect(Set(problems.keys) == Set(fields.map(\.key)))
        #expect(RowValidator.validate(["n": 11], fields: fields)["n"] == "Enter 10 or less")
        #expect(RowValidator.validate(["n": "eleven"], fields: fields)["n"] == "Enter a number")
        #expect(RowValidator.validate(["n": 99], fields: fields, changedKeys: ["code"]).isEmpty, "only the changed keys")
        #expect(!RowValidator.isValidPattern("(unclosed"))
    }

    @Test func defaultsFillFixedAndDynamicValues() {
        let fields = [
            field(["key": "status", "label": "Status", "type": "select", "default_value": "todo"]),
            field(["key": "day", "label": "Day", "type": "date", "default_dynamic": "today"]),
            field(["key": "at", "label": "At", "type": "datetime", "default_dynamic": "now"]),
            field(["key": "owner", "label": "Owner", "type": "user", "default_dynamic": "current_user"]),
        ]
        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        let data = RowValidator.defaults(for: fields, userID: "u_ada", now: now, timeZone: TimeZone(identifier: "UTC")!)
        #expect(data["status"] == "todo")
        #expect(data["day"] == "2026-01-01")
        #expect(data["at"] == "2026-01-01T00:00:00Z")
        #expect(data["owner"] == "u_ada")
    }
}
