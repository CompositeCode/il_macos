import Foundation
import ILCore

/// In-memory InterlinedList data for the mock API. Shapes follow the production schemas so the
/// app's generated client decodes them exactly as it would live responses (SPECIFICATION.md 18).
struct MockUser {
    var id: String
    var handle: String
    var displayName: String
    var email: String
    var password: String
    var bio: String?
    var isPrivate = false
    var twoFactorCode: String?
    var recoveryCode: String?
    var needsTerms = false
    var needsHandle = false
    var emailVerified = true
    var plan = "free"
    var pronouns: String?
    var location: String?
    var links: [String] = []
    var handleChangeAvailableAt: String?
    var mfaEnabled: Bool { twoFactorCode != nil }
}

struct MockMessage {
    var id: String
    var authorID: String
    var kind = "post"
    var visibility = "public"
    var status = "published"
    var content: String
    var contentWarning: String?
    var tags: [String] = []
    var parentID: String?
    var rootID: String?
    var subjectID: String?
    var orgID: String?
    var createdAt: Date
    var publishedAt: Date?
    var scheduledAt: Date?
    var edits: [(content: String, at: Date)] = []
    var diggers: Set<String> = []
    var pushers: Set<String> = []
    var bookmarkedBy: Set<String> = []
    var reports: [String: String] = [:]
}

struct MockNotification {
    var id: String
    var recipientID: String
    var category: String
    var actorID: String
    var title: String
    var body: String?
    var route: String
    var createdAt: Date
    var state = "unread"
}

/// Deterministic IDs in the production format (`m_…`, `u_…`), so routing and pattern checks work.
struct MockIDs {
    private var counter = 0
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    mutating func next(_ prefix: String) -> String {
        counter += 1
        var value = counter
        var chars: [Character] = []
        for _ in 0..<25 {
            chars.append(Self.alphabet[value % 32])
            value /= 32
        }
        return "\(prefix)_0\(String(chars.reversed()))"
    }
}

/// Accounts the end-to-end tests sign in with. Passwords and codes are test-only values.
public enum MockAccounts {
    public static let password = "correct horse battery staple"
    public static let ada = "ada@example.com"            // plain sign-in, seeded content
    public static let mfa = "grace@example.com"          // two-factor: code 123456 or recovery code
    public static let terms = "terms@example.com"        // must accept the terms first
    public static let newcomer = "newcomer@example.com"  // must claim a handle first
    public static let twoFactorCode = "123456"
    public static let recoveryCode = "ABCD-EFGH-IJKL"
}

final class MockState: @unchecked Sendable {
    let lock = NSRecursiveLock()
    var ids = MockIDs()
    var users: [String: MockUser] = [:]
    var tokens: [String: String] = [:]          // access token → user id
    var refreshTokens: [String: String] = [:]   // refresh token → user id
    var mfaTickets: [String: String] = [:]      // ticket → user id
    var follows: Set<String> = []               // "follower>followee"
    var followRequests: Set<String> = []
    var blocks: Set<String> = []
    var mutes: Set<String> = []
    var tagFollows: [String: Set<String>] = [:]
    var messages: [MockMessage] = []
    var notifications: [MockNotification] = []
    var settings: [String: [String: JSONValue]] = [:]
    /// Organizations: id → name, and id → member → "active" | "pending"; roles separately.
    var orgs: [String: (name: String, description: String?)] = [:]
    var orgMembers: [String: [String: String]] = [:]
    var orgRoles: [String: [String: String]] = [:]
    var now = Date(timeIntervalSince1970: 1_797_000_000) // fixed clock for stable screenshots
    let termsVersion = "2026-12-17"

    init() { seed() }

    func tick() -> Date {
        now = now.addingTimeInterval(60)
        return now
    }

    // MARK: - Seed

    private func seed() {
        let ada = addUser(handle: "ada", name: "Ada Lovelace", email: MockAccounts.ada, bio: "Analytical engines and **poetical science**.")
        users[ada]?.plan = "standard" // AI features are testable as Ada; the other accounts are Free
        let grace = addUser(handle: "grace", name: "Grace Hopper", email: MockAccounts.mfa, bio: "It's easier to ask forgiveness.")
        users[grace]?.twoFactorCode = MockAccounts.twoFactorCode
        users[grace]?.recoveryCode = MockAccounts.recoveryCode
        let terms = addUser(handle: "terry", name: "Terry Terms", email: MockAccounts.terms)
        users[terms]?.needsTerms = true
        let newcomer = addUser(handle: "", name: "New Comer", email: MockAccounts.newcomer)
        users[newcomer]?.needsHandle = true
        let linus = addUser(handle: "linus", name: "Linus Pauling", email: "linus@example.com", bio: "Vitamins and valence.")
        let hedy = addUser(handle: "hedy", name: "Hedy Lamarr", email: "hedy@example.com", bio: "Frequency hopping.")
        users[hedy]?.isPrivate = true

        follows.insert("\(ada)>\(grace)")
        follows.insert("\(grace)>\(ada)")
        follows.insert("\(linus)>\(ada)")
        let mary = addUser(handle: "mary", name: "Mary Somerville", email: "mary.s@example.com", bio: "Connexion of the physical sciences.")
        followRequests.insert("\(mary)>\(hedy)") // Hedy (private) has a request waiting

        let society = "org_0ANALYTICAL0SOCIETY0000000"
        orgs[society] = ("Analytical Society", "Engines, poetry and punch cards.")
        orgMembers[society] = [ada: "active", grace: "active"]
        orgRoles[society] = [ada: "org_admin", grace: "member"]
        let club = "org_0DIFFERENCE0ENGINE0CLUB00"
        orgs[club] = ("Difference Engine Club", nil)
        orgMembers[club] = [linus: "active", ada: "pending"]
        orgRoles[club] = [linus: "org_admin", ada: "member"]
        let orgPost = post(by: grace, "Society meeting moved to Thursday.", visibility: "org")
        if let index = messages.firstIndex(where: { $0.id == orgPost }) { messages[index].orgID = society }

        let first = post(by: grace, "Debugging tip: if it moved, it might be a moth. #history", tags: ["history"])
        _ = post(by: linus, "Chemistry is the study of bonds you can't see. #science", tags: ["science"])
        _ = post(by: ada, "Notes on the Analytical Engine, part one.")
        _ = reply(by: ada, to: first, "Pinned to the logbook, I hope.")

        notify(ada, category: "social.follow", actor: linus, title: "Linus Pauling followed you", route: "/@linus")
        notify(ada, category: "message.reply", actor: grace, title: "Grace Hopper replied to you",
               body: "Pinned to the logbook, I hope.", route: "/@grace/m/\(first)")
    }

    @discardableResult
    func addUser(handle: String, name: String, email: String, bio: String? = nil) -> String {
        let id = ids.next("u")
        users[id] = MockUser(id: id, handle: handle, displayName: name, email: email,
                             password: MockAccounts.password, bio: bio)
        return id
    }

    @discardableResult
    func post(by author: String, _ content: String, tags: [String] = [], visibility: String = "public") -> String {
        let id = ids.next("m")
        let at = tick()
        messages.append(MockMessage(id: id, authorID: author, visibility: visibility, content: content,
                                    tags: tags, createdAt: at, publishedAt: at))
        return id
    }

    @discardableResult
    func reply(by author: String, to parent: String, _ content: String) -> String {
        let id = ids.next("m")
        let at = tick()
        let root = messages.first { $0.id == parent }?.rootID ?? parent
        messages.append(MockMessage(id: id, authorID: author, kind: "reply", content: content,
                                    parentID: parent, rootID: root, createdAt: at, publishedAt: at))
        return id
    }

    @discardableResult
    func notify(_ recipient: String, category: String, actor: String, title: String, body: String? = nil, route: String) -> String {
        let id = ids.next("n")
        notifications.append(MockNotification(id: id, recipientID: recipient, category: category, actorID: actor,
                                              title: title, body: body, route: route, createdAt: tick()))
        return id
    }

    // MARK: - Lookups

    func user(handleOrID value: String) -> MockUser? {
        if let user = users[value] { return user }
        let handle = value.hasPrefix("@") ? String(value.dropFirst()) : value
        return users.values.first { $0.handle.lowercased() == handle.lowercased() }
    }

    func message(_ id: String) -> MockMessage? { messages.first { $0.id == id } }

    func index(of id: String) -> Int? { messages.firstIndex { $0.id == id } }

    func isFollowing(_ follower: String, _ followee: String) -> Bool { follows.contains("\(follower)>\(followee)") }

    func canSee(_ message: MockMessage, viewer: String) -> Bool {
        guard message.status != "deleted" || message.authorID == viewer else { return false }
        switch message.visibility {
        case "public": return true
        case "followers": return message.authorID == viewer || isFollowing(viewer, message.authorID)
        case "org": return message.orgID.map { orgMembers[$0]?[viewer] == "active" } ?? false
        default: return message.authorID == viewer
        }
    }

    func appSettings(_ userID: String) -> [String: JSONValue] {
        var defaults: [String: JSONValue] = [
            "default_visibility": "public", "default_timeline_tab": "following", "remember_timeline_tab": false,
            "show_replies_in_timeline": false, "messages_per_page": 30, "message_soft_limit": 666,
            "link_previews": true, "autoplay": true, "reduced_motion": "system", "density": "comfortable",
            "dm_policy": "mutuals", "mention_policy": "anyone", "discoverable": true, "noindex": false,
            "private_account": .bool(users[userID]?.isPrivate ?? false), "default_syndication_targets": [],
        ]
        for (key, value) in settings[userID] ?? [:] { defaults[key] = value }
        return defaults
    }

    /// Direct messages (MockDMState.swift), seeded on first use.
    let dm = MockDMStore()
}
