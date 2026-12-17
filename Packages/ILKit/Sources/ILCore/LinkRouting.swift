import Foundation

/// Turns InterlinedList URLs and `route` values into in-app destinations (SPECIFICATION.md 4.4).
public enum AppRoute: Equatable, Sendable {
    case profile(handle: String)
    case message(handle: String, id: String)
    case tag(String)
    case list(String)
    case document(String)
    case blogPost(handle: String, slug: String)
    case conversation(String)
    case shareLink(String)
    case invite(String)
    case verifyEmail(token: String)
    case resetPassword(token: String)
    case web(URL)

    public static func parse(_ value: String, base: URL = URL(string: "https://interlinedlist.com")!) -> AppRoute? {
        guard let url = URL(string: value, relativeTo: base)?.absoluteURL else { return nil }
        if let host = url.host(), !host.hasSuffix("interlinedlist.com") { return .web(url) }
        let parts = url.path().split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func token() -> String? { query.first { $0.name == "token" }?.value }
        guard let first = parts.first else { return .web(url) }
        if first.hasPrefix("@") || first == "u" {
            let handle = first == "u" ? (parts.count > 1 ? parts[1] : "") : String(first.dropFirst())
            let rest = first == "u" ? Array(parts.dropFirst(2)) : Array(parts.dropFirst())
            switch (rest.first, rest.count) {
            case (nil, _): return .profile(handle: handle)
            case ("m", 2): return .message(handle: handle, id: rest[1])
            case ("lists", 2): return .list(rest[1])
            case ("docs", 2): return .document(rest[1])
            case ("blog", 2): return .blogPost(handle: handle, slug: rest[1])
            default: return .profile(handle: handle)
            }
        }
        switch (first, parts.count) {
        case ("tags", 2): return .tag(parts[1])
        case ("lists", 2): return .list(parts[1])
        case ("docs", 2): return .document(parts[1])
        case ("messages", 2): return .conversation(parts[1])
        case ("s", 2): return .shareLink(parts[1])
        case ("invites", 2): return .invite(parts[1])
        case ("verify-email", 1): return token().map { .verifyEmail(token: $0) } ?? .web(url)
        case ("reset-password", 1): return token().map { .resetPassword(token: $0) } ?? .web(url)
        default: return .web(url)
        }
    }
}

