import Foundation
import ILCore
import ILGrid
import Observation
import OSLog

private let logger = Logger(subsystem: "app.interlinedlist.mac", category: "References")

/// A person a `user` field can point at.
struct PersonRef: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var handle: String
    var avatarURL: URL?

    init(id: String, name: String, handle: String, avatarURL: URL? = nil) {
        self.id = id
        self.name = name
        self.handle = handle
        self.avatarURL = avatarURL
    }

    init(_ person: PersonItem) {
        self.init(id: person.id, name: person.displayName, handle: person.handle, avatarURL: person.avatarURL)
    }
}

/// A row a `list_ref` field can point at, by its list's title field.
struct RowRef: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
}

/// Finds and looks up people and rows for person and link-to-row fields (Dependency Inversion: pickers and
/// the resolver never see `Session`).
protocol ReferenceLookup: Sendable {
    /// People to offer before anything is typed (people the person follows).
    func suggestedPeople() async throws -> [PersonRef]
    func searchPeople(_ query: String) async throws -> [PersonRef]
    func person(_ id: String) async throws -> PersonRef
    /// Rows of a list matching `q` (empty: the first rows), titled by the list's title field.
    func searchRows(listID: String, query: String, limit: Int) async throws -> [RowRef]
    func row(listID: String, rowID: String) async throws -> RowRef
}

/// The live lookup: `GET /v1/search?type=people`, `GET /v1/users/{id}`, `GET /v1/users/{id}/following`,
/// `GET /v1/lists/{id}` (fields) and `GET /v1/lists/{id}/rows?q=` / `…/rows/{rowId}`.
final class SessionReferenceLookup: ReferenceLookup, @unchecked Sendable {
    let people: PeopleService
    let lists: ListService
    let myID: String
    private let lock = NSLock()
    private var titleFields: [String: FieldItem?] = [:]

    init(people: PeopleService, lists: ListService, myID: String) {
        self.people = people
        self.lists = lists
        self.myID = myID
    }

    @MainActor convenience init(session: Session) {
        self.init(people: session.people, lists: session.lists, myID: session.me.id)
    }

    func suggestedPeople() async throws -> [PersonRef] { try await people.following(myID).map(PersonRef.init) }
    func searchPeople(_ query: String) async throws -> [PersonRef] { try await people.search(query).map(PersonRef.init) }
    func person(_ id: String) async throws -> PersonRef { PersonRef(try await people.profile(id)) }

    func searchRows(listID: String, query: String, limit: Int) async throws -> [RowRef] {
        let field = try await titleField(listID)
        let page = try await lists.rowsPage(listID, search: query.isEmpty ? nil : query, limit: limit, includeTotal: false)
        return page.rows.map { RowRef(id: $0.id, title: Self.title(of: $0, field: field)) }
    }

    func row(listID: String, rowID: String) async throws -> RowRef {
        let field = try await titleField(listID)
        let row = try await lists.row(listID, rowID: rowID)
        return RowRef(id: row.id, title: Self.title(of: row, field: field))
    }

    private func titleField(_ listID: String) async throws -> FieldItem? {
        if let cached = lock.withLock({ titleFields[listID] }) { return cached }
        let field = Self.titleField(in: try await lists.list(listID).fields)
        lock.withLock { titleFields[listID] = .some(field) }
        return field
    }

    /// A list's title field: the first text-like field, else the first field.
    static func titleField(in fields: [FieldItem]) -> FieldItem? {
        let live = fields.filter { !$0.isArchived }.sorted { $0.displayOrder < $1.displayOrder }
        return live.first { ["text", "textarea", "email", "url"].contains($0.type) } ?? live.first
    }

    static func title(of row: RowItem, field: FieldItem?) -> String {
        guard let field else { return row.id }
        return FieldEditing.display(row.data[field.key], field).nonEmpty ?? "Untitled"
    }
}

/// Names for the IDs that person and link-to-row cells hold, looked up once and cached for the window.
/// Cells ask synchronously; unknown IDs show as they are until their name arrives, then `onResolve` fires
/// (coalesced) so the grid can refresh its visible cells.
@MainActor
@Observable
final class ReferenceResolver {
    @ObservationIgnored let lookup: any ReferenceLookup
    let me: PersonRef
    private(set) var people: [String: PersonRef] = [:]
    /// `"<listID>/<rowID>"` → title.
    private(set) var rows: [String: String] = [:]
    /// Bumped whenever names arrive.
    private(set) var revision = 0
    @ObservationIgnored var onResolve: (() -> Void)?
    @ObservationIgnored private var inflight: Set<String> = []
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var notifyScheduled = false
    /// Lookups started (tests).
    @ObservationIgnored private(set) var lookups = 0

    init(lookup: any ReferenceLookup, me: PersonRef) {
        self.lookup = lookup
        self.me = me
        people[me.id] = me
    }

    convenience init(session: Session) {
        self.init(lookup: SessionReferenceLookup(session: session),
                  me: PersonRef(id: session.me.id, name: session.me.displayName, handle: session.me.handle,
                                avatarURL: session.me.avatarUrl.flatMap(URL.init(string:))))
    }

    // MARK: Cache

    func remember(_ person: PersonRef) {
        guard people[person.id] != person else { return }
        people[person.id] = person
    }

    func remember(_ row: RowRef, listID: String) {
        rows["\(listID)/\(row.id)"] = row.title
    }

    /// The person if known; otherwise starts a lookup and returns nil.
    func person(_ id: String) -> PersonRef? {
        if let known = people[id] { return known }
        resolve(id) { [lookup] in .person(try await lookup.person(id)) }
        return nil
    }

    /// The row's title if known; otherwise starts a lookup and returns nil.
    func rowTitle(_ id: String, listID: String) -> String? {
        let key = "\(listID)/\(id)"
        if let known = rows[key] { return known }
        resolve(key) { [lookup] in .row(try await lookup.row(listID: listID, rowID: id), listID) }
        return nil
    }

    /// Display text for a person or link-to-row value (one ID or an array), with IDs that aren't known yet as is.
    func display(_ value: JSONValue?, type: String, listID: String?) -> String? {
        guard type == "user" || type == "list_ref", let value else { return nil }
        let ids = value.arrayValue?.compactMap(\.stringValue) ?? value.stringValue.map { [$0] } ?? []
        guard !ids.isEmpty else { return nil }
        return ids.map { id in
            if type == "user" { return person(id)?.name ?? id }
            guard let listID else { return id }
            return rowTitle(id, listID: listID) ?? id
        }.joined(separator: ", ")
    }

    /// For the grid's `displayText` hook.
    func display(_ value: JSONValue, field: GridField) -> String? {
        switch field.type {
        case .user: display(value, type: "user", listID: nil)
        case .listRef: display(value, type: "list_ref", listID: field.referenceListID)
        default: nil
        }
    }

    private enum Resolved { case person(PersonRef), row(RowRef, String) }

    private func resolve(_ key: String, _ work: @escaping @Sendable () async throws -> Resolved) {
        guard !inflight.contains(key), !failed.contains(key) else { return }
        inflight.insert(key)
        lookups += 1
        Task { [weak self] in
            do {
                let resolved = try await work()
                guard let self else { return }
                inflight.remove(key)
                switch resolved {
                case .person(let person): remember(person)
                case .row(let row, let listID): remember(row, listID: listID)
                }
                scheduleNotify()
            } catch {
                logger.error("Looking up \(key, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                self?.inflight.remove(key)
                self?.failed.insert(key)
            }
        }
    }

    private func scheduleNotify() {
        guard !notifyScheduled else { return }
        notifyScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self else { return }
            notifyScheduled = false
            revision += 1
            onResolve?()
        }
    }

    /// Waits until no lookups are running (tests).
    func waitUntilIdle() async {
        while !inflight.isEmpty || notifyScheduled { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
