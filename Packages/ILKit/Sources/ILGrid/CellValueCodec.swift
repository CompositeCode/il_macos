import Foundation
import ILCore

public struct CellParseError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// Converts between stored row values (ListRow `data[key]` shapes) and the text shown, typed or pasted.
/// Pure and stateless so paste, editors and tests share one definition per type.
public enum CellValueCodec {
    // MARK: Display

    public static func display(_ value: JSONValue?, for field: GridField) -> String {
        guard let value, !value.isNull else { return "" }
        switch (field.type, value) {
        case (.boolean, .bool(let flag)): return flag ? "true" : "false"
        case (.number, .number(let number)), (.duration, .number(let number)): return formatNumber(number)
        case (.currency, .number(let number)): return Formatters.currency(field.currencyCode).string(from: NSNumber(value: number)) ?? formatNumber(number)
        case (.rating, .number(let number)): return String(repeating: "★", count: max(0, Int(number)))
        case (.date, .string(let text)): return Formatters.isoDate.date(from: text).map(Formatters.displayDate.string(from:)) ?? text
        case (.select, .string(let text)), (.priority, .string(let text)):
            return field.options.first { $0.value == text }?.label ?? text
        case (.multiselect, .array(let items)):
            return items.compactMap(\.stringValue).map { item in field.options.first { $0.value == item }?.label ?? item }.joined(separator: ", ")
        case (.location, .object(let object)):
            if let label = object["label"]?.stringValue { return label }
            return [object["lat"], object["lng"]].compactMap { $0.flatMap(numberValue).map(formatNumber) }.joined(separator: ", ")
        case (_, .string(let text)): return text
        case (_, .number(let number)): return formatNumber(number)
        case (_, .bool(let flag)): return flag ? "true" : "false"
        case (_, .array(let items)): return items.map { display($0, for: field) }.joined(separator: ", ")
        default: return value.jsonString()
        }
    }

    /// Text for copying as TSV (stable, machine-friendly: ISO dates, raw numbers, option values).
    public static func clipboardText(_ value: JSONValue?, for field: GridField) -> String {
        guard let value, !value.isNull else { return "" }
        switch (field.type, value) {
        case (.number, .number(let n)), (.currency, .number(let n)), (.rating, .number(let n)), (.duration, .number(let n)): return formatNumber(n)
        case (.boolean, .bool(let flag)): return flag ? "TRUE" : "FALSE"
        case (.multiselect, .array(let items)): return items.compactMap(\.stringValue).joined(separator: ", ")
        case (.location, .object(let object)):
            return [object["lat"], object["lng"]].compactMap { $0.flatMap(numberValue).map(formatNumber) }.joined(separator: ", ")
        case (_, .string(let text)): return text
        case (_, .array(let items)): return items.compactMap(\.stringValue).joined(separator: ", ")
        default: return display(value, for: field)
        }
    }

    // MARK: Parse

    /// Parses typed or pasted text into the stored shape. Empty text clears (`.null`).
    public static func parse(_ raw: String, for field: GridField) -> Result<JSONValue, CellParseError> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .success(.null) }
        switch field.type {
        case .text, .textarea, .markdown:
            return .success(.string(field.type == .text ? raw.replacingOccurrences(of: "\n", with: " ") : raw))
        case .email:
            let valid = text.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
            return valid ? .success(.string(text)) : .failure(CellParseError("Enter an email address."))
        case .url:
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
                return .failure(CellParseError("Enter an http or https link."))
            }
            return .success(.string(text))
        case .tel:
            let valid = text.range(of: #"^\+?[0-9 ().\-]+$"#, options: .regularExpression) != nil
            return valid ? .success(.string(text)) : .failure(CellParseError("Use digits, spaces, + ( ) . -"))
        case .number, .currency:
            return parseNumber(text).map { .success(.number($0)) } ?? .failure(CellParseError("Enter a number."))
        case .duration:
            guard let number = parseNumber(text), number >= 0, number == number.rounded() else {
                return .failure(CellParseError("Enter a whole number of zero or more."))
            }
            return .success(.number(number))
        case .rating:
            let stars = text.filter { $0 == "★" }.count
            let value = stars > 0 ? Double(stars) : parseNumber(text)
            guard let value, value == value.rounded(), value >= 0, value <= Double(field.ratingMax) else {
                return .failure(CellParseError("Enter a rating from 0 to \(field.ratingMax)."))
            }
            return .success(.number(value))
        case .boolean:
            switch text.lowercased() {
            case "true", "yes", "y", "1", "x", "✓", "✔", "checked", "on": return .success(.bool(true))
            case "false", "no", "n", "0", "unchecked", "off": return .success(.bool(false))
            default: return .failure(CellParseError("Use true or false."))
            }
        case .date:
            if let date = Formatters.isoDate.date(from: text) ?? Formatters.usDate.date(from: text) ?? Formatters.displayDate.date(from: text) {
                return .success(.string(Formatters.isoDate.string(from: date)))
            }
            return .failure(CellParseError("Enter a date like 2026-12-17."))
        case .datetime:
            if let date = Formatters.isoDateTime.date(from: text) ?? Formatters.isoDateTimeFractional.date(from: text) {
                return .success(.string(Formatters.isoDateTime.string(from: date)))
            }
            return .failure(CellParseError("Enter a date and time like 2026-12-17T09:30:00Z."))
        case .select, .priority:
            return matchOption(text, in: field).map { .success(.string($0)) }
                ?? .failure(CellParseError("“\(text)” isn't an option."))
        case .multiselect:
            var values: [JSONValue] = []
            for part in text.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
                guard let value = matchOption(part, in: field) else { return .failure(CellParseError("“\(part)” isn't an option.")) }
                if !values.contains(.string(value)) { values.append(.string(value)) }
            }
            return .success(.array(values))
        case .location:
            let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let lat = Double(parts[0]), let lng = Double(parts[1]),
                  (-90...90).contains(lat), (-180...180).contains(lng) else {
                return .failure(CellParseError("Enter latitude, longitude."))
            }
            return .success(["lat": .number(lat), "lng": .number(lng)])
        case .user: return prefixedID(text, prefix: "u_", noun: "person")
        case .listRef: return prefixedID(text, prefix: "r_", noun: "row")
        case .image, .file: return prefixedID(text, prefix: "md_", noun: "file")
        }
    }

    // MARK: Helpers

    static func formatNumber(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
    }

    static func numberValue(_ value: JSONValue) -> Double? {
        if case .number(let number) = value { return number }
        return nil
    }

    /// Accepts `1234.5`, `1,234.50`, `$1,234.50`, `(12)` style negatives from spreadsheets.
    static func parseNumber(_ text: String) -> Double? {
        var cleaned = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
        var negative = false
        if cleaned.hasPrefix("("), cleaned.hasSuffix(")") { negative = true; cleaned = String(cleaned.dropFirst().dropLast()) }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥%"))
        guard let number = Double(cleaned), number.isFinite else { return nil }
        return negative ? -number : number
    }

    static func matchOption(_ text: String, in field: GridField) -> String? {
        field.options.first { $0.value == text }?.value
            ?? field.options.first { $0.label.caseInsensitiveCompare(text) == .orderedSame || $0.value.caseInsensitiveCompare(text) == .orderedSame }?.value
    }

    private static func prefixedID(_ text: String, prefix: String, noun: String) -> Result<JSONValue, CellParseError> {
        text.hasPrefix(prefix) ? .success(.string(text)) : .failure(CellParseError("Pick a \(noun)."))
    }
}

/// Formatters are expensive to create; build each once. Formatter reads are thread-safe on macOS 15.
enum Formatters {
    static let isoDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let usDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "M/d/yyyy"
        return formatter
    }()

    static let displayDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    nonisolated(unsafe) static let isoDateTime: ISO8601DateFormatter = ISO8601DateFormatter()

    nonisolated(unsafe) static let isoDateTimeFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static var currencyFormatters: [String: NumberFormatter] = [:]
    private static let lock = NSLock()

    static func currency(_ code: String?) -> NumberFormatter {
        let code = code ?? "USD"
        lock.lock()
        defer { lock.unlock() }
        if let formatter = currencyFormatters[code] { return formatter }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        currencyFormatters[code] = formatter
        return formatter
    }
}
