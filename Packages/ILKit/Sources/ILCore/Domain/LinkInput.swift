import Foundation

/// The URL typed into a document's link sheet (⌘K).
public enum LinkInput {
    /// Trims the input and adds `https://` to a bare domain; nil when empty.
    public static func normalized(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if trimmed.contains("://") || trimmed.hasPrefix("mailto:") || trimmed.hasPrefix("/") || trimmed.hasPrefix("#") { return trimmed }
        return "https://" + trimmed
    }
}
