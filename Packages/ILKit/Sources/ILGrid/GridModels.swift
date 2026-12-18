import Foundation
import ILCore

/// The 21 list field types (SPECIFICATION.md 8.4); raw values match the API.
public enum GridFieldType: String, Sendable, CaseIterable, Codable, Hashable {
    case text, textarea, markdown, number, currency, boolean, date, datetime, email, url, tel
    case select, multiselect, priority, rating, duration, location, user
    case listRef = "list_ref"
    case image, file

    /// Types the grid edits inline with a text field.
    var isTextEditable: Bool {
        switch self {
        case .text, .textarea, .markdown, .number, .currency, .email, .url, .tel, .duration, .datetime: true
        default: false
        }
    }

    var isNumeric: Bool { self == .number || self == .currency || self == .duration || self == .rating }
}

public struct GridFieldOption: Hashable, Sendable {
    public var value: String
    public var label: String

    public init(value: String, label: String? = nil) {
        self.value = value
        self.label = label ?? value.capitalized
    }
}

/// One column of the grid: a list field.
public struct GridField: Identifiable, Hashable, Sendable {
    public var key: String
    public var label: String
    public var type: GridFieldType
    public var options: [GridFieldOption]
    /// Upper bound for `rating` (`validation.max`, default 5).
    public var ratingMax: Int
    /// `validation.currency` for `currency` fields.
    public var currencyCode: String?
    public var width: Double
    /// `validation.multiple` (person and link-to-row fields hold an array).
    public var isMultiple: Bool
    /// `validation.list_id` for link-to-row fields.
    public var referenceListID: String?

    public var id: String { key }

    public init(key: String, label: String, type: GridFieldType, options: [GridFieldOption] = [],
                ratingMax: Int = 5, currencyCode: String? = nil, width: Double = 140,
                isMultiple: Bool = false, referenceListID: String? = nil) {
        self.key = key
        self.label = label
        self.type = type
        self.options = type == .priority && options.isEmpty
            ? ["low", "medium", "high", "urgent"].map { GridFieldOption(value: $0) }
            : options
        self.ratingMax = ratingMax
        self.currencyCode = currencyCode
        self.width = width
        self.isMultiple = isMultiple
        self.referenceListID = referenceListID
    }
}

/// A list row as the grid sees it (the API's `ListRow`, trimmed to what the grid needs).
public struct GridRow: Identifiable, Hashable, Sendable {
    public var id: String
    /// Row version; the row ETag is `W/"<version>"`.
    public var version: Int
    /// Fractional index (C collation).
    public var position: String
    /// Values by field key; absent = empty.
    public var data: [String: JSONValue]

    public init(id: String, version: Int, position: String, data: [String: JSONValue]) {
        self.id = id
        self.version = version
        self.position = position
        self.data = data
    }

    public var etag: String { "W/\"\(version)\"" }

    public subscript(key: String) -> JSONValue? {
        get { data[key] }
        set {
            if let newValue, !newValue.isNull { data[key] = newValue } else { data.removeValue(forKey: key) }
        }
    }
}

/// One page of rows (`GET /v1/lists/{id}/rows` → `{data, page}`).
public struct GridPage: Sendable, Equatable {
    public var rows: [GridRow]
    public var offset: Int
    /// `page.total` (with `include=total`); the server caps it.
    public var total: Int?
    public var hasMore: Bool
    public var nextCursor: String?

    public init(rows: [GridRow], offset: Int, total: Int?, hasMore: Bool, nextCursor: String? = nil) {
        self.rows = rows
        self.offset = offset
        self.total = total
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }
}

/// One item of `error.details.conflicts` on a row 409 `version_conflict`.
public struct GridConflict: Hashable, Sendable {
    public var key: String
    public var base: JSONValue?
    public var mine: JSONValue?
    public var theirs: JSONValue?

    public init(key: String, base: JSONValue?, mine: JSONValue?, theirs: JSONValue?) {
        self.key = key
        self.base = base
        self.mine = mine
        self.theirs = theirs
    }
}

public enum GridRowPlacement: Hashable, Sendable {
    case after(rowID: String)
    case before(rowID: String)

    /// Body of `PUT …/rows/{rowId}/position`.
    public var body: [String: JSONValue] {
        switch self {
        case .after(let id): ["after_id": .string(id)]
        case .before(let id): ["before_id": .string(id)]
        }
    }
}

/// Write failures the grid understands; a client maps `ILError` into these at the boundary.
public enum GridWriteError: Error, Equatable, Sendable {
    /// 409 `version_conflict`: `details.conflicts` and `details.current`.
    case versionConflict(conflicts: [GridConflict], current: GridRow)
    /// 422 `validation_failed`: field key → message.
    case validationFailed([String: String])
    case notFound
    case other(String)
}
