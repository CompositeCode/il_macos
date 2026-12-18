import AppKit
import Foundation
import UniformTypeIdentifiers
import ILMock
import Testing
@testable import ILCore
@testable import ILGrid
@testable import ILListsFeature

/// Person and link-to-row fields: searching people and rows, single and multiple values, and names (not IDs)
/// in cells, cached per window.
@MainActor
struct ReferenceTests {
    let mock = MockInterlinedList()

    /// A "Book club" list whose `picked_by` (person, multiple) and `book` (link to a Reading log row) fields
    /// point at people and at Reading log rows.
    func bookClub(_ session: Session) async throws -> (club: ListItem, reading: ListItem) {
        let reading = try await readingLog(session)
        let club = try await session.lists.create(title: "Book club", description: nil, visibility: "private", folderID: nil, parentListID: nil, fields: [
            ["key": "meeting", "label": "Meeting", "type": "text", "required": false, "hidden": false],
            ["key": "host", "label": "Host", "type": "user", "required": false, "hidden": false, "default_dynamic": "current_user"],
            ["key": "picked_by", "label": "Picked by", "type": "user", "required": false, "hidden": false, "validation": ["multiple": true]],
            ["key": "book", "label": "Book", "type": "list_ref", "required": false, "hidden": false, "validation": ["list_id": .string(reading.id)]],
        ])
        return (club, reading)
    }

    @Test func searchesPeopleAndRows() async throws {
        let session = try await signedIn(mock)
        let (_, reading) = try await bookClub(session)
        let lookup = SessionReferenceLookup(session: session)
        #expect(try await lookup.suggestedPeople().map(\.handle) == ["grace"], "before typing: the people Ada follows")
        #expect(try await lookup.searchPeople("grace").first?.name == "Grace Hopper")
        let rows = try await lookup.searchRows(listID: reading.id, query: "somerville", limit: 20)
        #expect(rows.map(\.title).sorted() == ["Mechanism of the Heavens", "On the Connexion of the Physical Sciences"],
                "rows match by any cell and are titled by the target list's title field")
        #expect(try await lookup.searchRows(listID: reading.id, query: "", limit: 2).count == 2)
    }

    @Test func choosingSetsOneIDOrTogglesInTheArray() {
        #expect(ReferenceValue.choosing("u_1", in: .string("u_0"), multiple: false) == .string("u_1"))
        let two = ReferenceValue.choosing("u_2", in: .array(["u_1"]), multiple: true)
        #expect(two == .array(["u_1", "u_2"]))
        #expect(ReferenceValue.choosing("u_1", in: two, multiple: true) == .array(["u_2"]))
        #expect(ReferenceValue.choosing("u_2", in: .array(["u_2"]), multiple: true) == nil, "removing the last one empties the cell")
        #expect(ReferenceValue.ids(.string("r_1")) == ["r_1"])
    }

    @Test func cellsShowNamesLookedUpOnceAndCached() async throws {
        let session = try await signedIn(mock)
        let (club, reading) = try await bookClub(session)
        let grace = try await session.people.profile("grace")
        let book = try #require(try await session.lists.rowsPage(reading.id, search: "Sketch").rows.first)
        _ = try await session.lists.addRow(club.id, data: ["meeting": "January", "host": .string(session.me.id),
                                                           "picked_by": .array([.string(grace.id), .string(session.me.id)]),
                                                           "book": .string(book.id)])
        let resolver = ReferenceResolver(session: session)
        var refreshes = 0
        resolver.onResolve = { refreshes += 1 }
        let fields = try await session.lists.list(club.id).fields
        let picked = GridField(try #require(fields.first { $0.key == "picked_by" }))
        let bookField = GridField(try #require(fields.first { $0.key == "book" }))
        #expect(picked.isMultiple)
        #expect(bookField.referenceListID == reading.id)

        // The current person is known up front; others show their ID until the lookup lands.
        #expect(resolver.display(.string(session.me.id), field: GridField(key: "host", label: "Host", type: .user)) == "Ada Lovelace")
        #expect(resolver.display(.array([.string(grace.id), .string(session.me.id)]), field: picked) == "\(grace.id), Ada Lovelace")
        #expect(resolver.display(.string(book.id), field: bookField) == book.id)
        await resolver.waitUntilIdle()
        #expect(refreshes >= 1, "the grid is told to refresh its visible cells")
        #expect(resolver.display(.array([.string(grace.id), .string(session.me.id)]), field: picked) == "Grace Hopper, Ada Lovelace")
        #expect(resolver.display(.string(book.id), field: bookField) == "Sketch of the Analytical Engine")
        // Cached: asking again doesn't look anything up.
        let lookups = resolver.lookups
        _ = resolver.display(.string(book.id), field: bookField)
        _ = resolver.display(.string(grace.id), field: picked)
        #expect(resolver.lookups == lookups)
        // An unknown ID is looked up once and then left as is.
        #expect(resolver.display(.string("u_missing"), field: picked) == "u_missing")
        await resolver.waitUntilIdle()
        _ = resolver.display(.string("u_missing"), field: picked)
        #expect(resolver.lookups == lookups + 1)
    }

    @Test func gridRowsDragAsSendToItems() async throws {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListGridModel(listID: list.id, api: session.lists, configuration: immediatePaging)
        model.start()
        await model.cache.waitUntilIdle()
        let row = try #require(model.cache.row(at: 1))
        let item = try #require(model.dragItem(forRowAt: 1))
        let data = try #require(item.data(forType: NSPasteboard.PasteboardType(UTType.interlinedListSendItem.identifier)))
        #expect(try JSONDecoder().decode(SendDragItem.self, from: data) == .row(row.id, listID: list.id))
        #expect(model.dragItem(forRowAt: 99) == nil, "rows that haven't loaded can't be dragged")
    }

    @Test func theAddRowFormDefaultsAPersonFieldToTheCurrentPerson() async throws {
        let session = try await signedIn(mock)
        let (club, _) = try await bookClub(session)
        let fields = try await session.lists.list(club.id).fields
        #expect(RowValidator.defaults(for: fields, userID: session.me.id)["host"] == .string(session.me.id))
    }

    @Test func theWindowShowsNamesOnBoardsAndInTheGrid() async throws {
        let session = try await signedIn(mock)
        let (club, _) = try await bookClub(session)
        let grace = try await session.people.profile("grace")
        _ = try await session.lists.addRow(club.id, data: ["meeting": "February", "host": .string(grace.id)])
        let model = ListWindowModel(listID: club.id)
        await model.load(session)
        let host = try #require(model.fields.first { $0.key == "host" })
        let references = try #require(model.references)
        _ = model.display(.string(grace.id), host)
        await references.waitUntilIdle()
        #expect(model.display(.string(grace.id), host) == "Grace Hopper")

        // Grid: the displayText hook formats person cells; group headers use it too.
        let grid = try #require(model.grid)
        await grid.cache.waitUntilIdle()
        let controller = GridTableController(dataSource: grid.cache, fields: grid.gridFields)
        controller.displayText = { references.display($1, field: $0) }
        controller.setGrouping(GridGrouping(field: GridField(host)))
        #expect(controller.layout.map { $0.headers.map { controller.groupLabel(for: $0.key) } } == ["Grace Hopper"])
    }
}
