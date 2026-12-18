import Foundation
import ILCore
import Observation

/// Sidebar destinations (SPECIFICATION.md 4.1).
public enum SidebarItem: Hashable, Sendable {
    case home
    case drafts
    case scheduled
    case bookmarks
    case explore
    case followRequests
    case notifications
    case directMessages(startWith: String?)
    case blog(mine: Bool)
    case organizations
    case documents
    case lists
    case profile(String)
    case tag(String)
    case search(String)
}

/// Navigation state shared by the main window.
@MainActor
@Observable
public final class AppRouter {
    public var selection: SidebarItem? = .home
    /// A message opened in the detail column (thread view).
    public var openMessageID: String?
    public var webFallback: URL?
    /// Shows File ▸ Open Link….
    public var openLinkRequested = false
    /// A document to open in its own window (handled by the app's WindowGroup).
    public var openDocumentID: String?
    /// A list to open in its own window.
    public var openListID: String?
    /// A share link or invite token to open in the app.
    public var pendingShareToken: (token: String, isInvite: Bool)?

    public init() {}

    public func open(_ route: AppRoute) {
        switch route {
        case .profile(let handle): selection = .profile(handle); openMessageID = nil
        case .message(_, let id): openMessageID = id
        case .tag(let tag): selection = .tag(tag); openMessageID = nil
        case .conversation: selection = .directMessages(startWith: nil)
        case .document(let id): openDocumentID = id
        case .list(let id): openListID = id
        case .shareLink(let token): pendingShareToken = (token, false)
        case .invite(let token): pendingShareToken = (token, true)
        default:
            // Screens that arrive in later phases open on the website for now.
            webFallback = Self.webURL(for: route)
        }
    }

    public func open(route string: String) {
        if let route = AppRoute.parse(string) { open(route) }
    }

    static func webURL(for route: AppRoute) -> URL? {
        let base = "https://interlinedlist.com"
        switch route {
        case .web(let url): return url
        case .list(let id): return URL(string: "\(base)/lists/\(id)")
        case .document(let id): return URL(string: "\(base)/docs/\(id)")
        case .blogPost(let handle, let slug): return URL(string: "\(base)/@\(handle)/blog/\(slug)")
        case .conversation(let id): return URL(string: "\(base)/messages/\(id)")
        case .shareLink(let token): return URL(string: "\(base)/s/\(token)")
        case .invite(let token): return URL(string: "\(base)/invites/\(token)")
        case .verifyEmail(let token): return URL(string: "\(base)/verify-email?token=\(token)")
        case .resetPassword(let token): return URL(string: "\(base)/reset-password?token=\(token)")
        case .profile(let handle): return URL(string: "\(base)/@\(handle)")
        case .message(let handle, let id): return URL(string: "\(base)/@\(handle)/m/\(id)")
        case .tag(let tag): return URL(string: "\(base)/tags/\(tag)")
        }
    }
}
