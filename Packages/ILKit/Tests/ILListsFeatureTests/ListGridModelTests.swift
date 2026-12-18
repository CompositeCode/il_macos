import AppKit
import Foundation
import ILMock
import Testing
@testable import ILCore
@testable import ILGrid
@testable import ILListsFeature

/// The table view's model: edits with local validation, the conflict hook, paste, delete with undo, live updates.
@MainActor
struct ListGridModelTests {
    let mock = MockInterlinedList()

    func loaded() async throws -> (Session, ListItem, ListGridModel) {
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListGridModel(listID: list.id, api: session.lists, configuration: immediatePaging)
        model.setFields(list.fields, hidden: [])
        model.start()
        await model.cache.waitUntilIdle()
        model.cache.visibleRangeDidChange(0..<10)
        await model.cache.waitUntilIdle()
        return (session, list, model)
    }

    @Test func columnsFollowVisibleFieldsAndViewOrder() async throws {
        let (_, list, model) = try await loaded()
        #expect(model.cache.rowCount == 4)
        #expect(model.gridFields.map(\.key) == ["title", "author", "status", "rating", "finished"])
        model.setFields(list.fields, hidden: ["author"], order: ["rating", "title"], widths: ["title": 300])
        #expect(model.gridFields.map(\.key) == ["rating", "title", "status", "finished"])
        #expect(model.gridFields.first { $0.key == "title" }?.width == 300)
        #expect(model.gridFields.first { $0.key == "status" }?.type == .select)
    }

    @Test func editsValidateLocallyThenSave() async throws {
        let (session, list, model) = try await loaded()
        let outcome = await model.commit(rowIndex: 0, key: "status", value: "archived")
        #expect(outcome == .failed("Choose one of the options"))
        #expect(model.message?.contains("Status") == true)
        guard case .saved(let saved) = await model.commit(rowIndex: 0, key: "author", value: "L. Menabrea") else {
            Issue.record("expected saved"); return
        }
        #expect(try await session.lists.row(list.id, rowID: saved.id).text("author") == "L. Menabrea")
        let blank = await model.commit(rowIndex: 0, key: "title", value: .null)
        #expect(blank == .failed("Required"), "title is required")
    }

    @Test func staleEditShowsTheConflictSheetAndKeepMineResolves() async throws {
        let (session, list, model) = try await loaded()
        let row = try #require(model.cache.row(at: 1))
        // Someone else changes the rating while this window still shows the old row.
        let other = try await signedIn(mock)
        _ = try await other.lists.updateRow(list.id, RowItem(row), changes: ["rating": 1])

        guard case .conflict = await model.commit(rowIndex: 1, key: "rating", value: 2) else { Issue.record("expected conflict"); return }
        let conflict = try #require(model.conflict)
        #expect(conflict.conflicts.map(\.key) == ["rating"])
        #expect(conflict.conflicts.first?.theirs == 1)
        #expect(model.cache.row(at: 1)?.data["rating"] == 1, "the grid shows theirs while the sheet is open")
        #expect(conflict.grid != nil)

        await model.resolve(conflict, choices: ["rating": .keepMine])
        #expect(model.conflict == nil)
        #expect(try await session.lists.row(list.id, rowID: row.id).data["rating"] == 2)
        #expect(model.cache.row(at: 1)?.data["rating"] == 2)
    }

    @Test func deleteWithUndoRestores() async throws {
        let (session, list, model) = try await loaded()
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let id = try #require(model.cache.row(at: 0)?.id)
        undo.beginUndoGrouping()
        let deleted = await model.delete(rowIndexes: [0])
        undo.endUndoGrouping()
        #expect(deleted == [id])
        #expect(await eventually { model.cache.rowCount == 3 })
        #expect(try await session.lists.rowsPage(list.id).total == 3)
        #expect(undo.canUndo)
        undo.undo()
        #expect(await eventually { model.cache.rowCount == 4 })
        #expect(try await session.lists.rowsPage(list.id).rows.contains { $0.id == id })
        #expect(undo.canRedo)
        undo.redo()
        #expect(await eventually { model.cache.rowCount == 3 }, "redo deletes again")
    }

    @Test func pasteUpdatesExistingRowsCreatesNewOnesAndUndoesAsOne() async throws {
        let (session, list, model) = try await loaded()
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let original = try #require(model.cache.row(at: 3))
        let plan = GridPastePlanner.plan(cells: [["Pasted title"], ["Brand new"]], anchorRow: 3, anchorColumn: 0,
                                         fields: model.gridFields, rowCount: model.cache.rowCount) { model.cache.row(at: $0) }
        #expect(plan.updates.count == 1)
        #expect(plan.newRowBatches.flatMap { $0 }.count == 1)
        undo.beginUndoGrouping()
        await model.paste(plan)
        undo.endUndoGrouping()
        #expect(try await session.lists.row(list.id, rowID: original.id).text("title") == "Pasted title")
        #expect(try await session.lists.rowsPage(list.id).total == 5)
        undo.undo()
        // Undo runs asynchronously (restore the title, then delete the new row): wait for the server, not the
        // cache, whose count may already read 4 before Undo has finished.
        var restored = try await session.lists.row(list.id, rowID: original.id)
        var total = try await session.lists.rowsPage(list.id).total
        let deadline = ContinuousClock.now + .seconds(3)
        while (restored.text("title") != original.data["title"]?.stringValue || total != 4), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            restored = try await session.lists.row(list.id, rowID: original.id)
            total = try await session.lists.rowsPage(list.id).total
        }
        #expect(restored.text("title") == original.data["title"]?.stringValue)
        #expect(total == 4)
        #expect(await eventually { model.cache.rowCount == 4 })
    }

    @Test func invalidPasteSendsNothing() async throws {
        let (session, list, model) = try await loaded()
        // Status column: "archived" isn't an option, so the whole paste is refused.
        let plan = GridPastePlanner.plan(cells: [["archived"]], anchorRow: 0, anchorColumn: 2,
                                         fields: model.gridFields, rowCount: model.cache.rowCount) { model.cache.row(at: $0) }
        await model.paste(plan)
        #expect(model.message != nil)
        #expect(try await session.lists.rowsPage(list.id).rows.allSatisfy { $0.text("status") != "archived" })
    }

    @Test func liveUpdatesRefetchNewerRowsAndReloadOnCreates() async throws {
        let (_, list, model) = try await loaded()
        model.refreshDelay = .milliseconds(10)
        let row = try #require(model.cache.row(at: 2))
        let other = try await signedIn(mock)
        guard case .saved(let saved) = try await other.lists.updateRow(list.id, RowItem(row), changes: ["author": "Mary Somerville"]) else {
            Issue.record("expected saved"); return
        }
        model.handle(RealtimeEvent(channel: "list/\(list.id)", type: "row.updated",
                                   data: ["row_id": .string(row.id), "version": .number(Double(saved.version))]))
        #expect(await eventually { model.cache.row(at: 2)?.data["author"] == "Mary Somerville" })

        // Events for other lists are ignored.
        model.handle(RealtimeEvent(channel: "list/l_other", type: "row.created", data: ["row_id": "r_x", "version": 1]))
        _ = try await other.lists.addRow(list.id, data: ["title": "From elsewhere"])
        model.handle(RealtimeEvent(channel: "list/\(list.id)", type: "row.created", data: ["row_id": "r_new", "version": 1]))
        #expect(await eventually { model.cache.rowCount == 5 })
    }

    @Test func ownDeletesDontReloadTwice() async throws {
        let (_, list, model) = try await loaded()
        let id = try #require(model.cache.row(at: 0)?.id)
        _ = await model.delete(rowIndexes: [0])
        await model.cache.waitUntilIdle()
        let requests = model.client.requestCount
        model.handle(RealtimeEvent(channel: "list/\(list.id)", type: "row.deleted", data: ["row_id": .string(id), "version": 2]))
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.client.requestCount == requests, "the window's own delete echo is skipped")
    }
}

/// Presence on `list/<id>/presence`: heartbeat, focus changes, other people's cursors.
@MainActor
struct ListPresenceTests {
    final class Recorder {
        var sent: [(channel: String, type: String, data: JSONValue)] = []
    }

    @Test func publishesFocusAndHeartbeats() async throws {
        let recorder = Recorder()
        let presence = ListPresence(listID: "l_1", myUserID: "u_me", heartbeat: .milliseconds(50)) { channel, type, data in
            recorder.sent.append((channel, type, data))
        }
        presence.start()
        #expect(await eventually { recorder.sent.count >= 2 }, "publishes at once, then every heartbeat")
        #expect(recorder.sent.first?.channel == "list/l_1/presence")
        #expect(recorder.sent.first?.type == "presence")
        presence.setFocus(rowID: "r_1", field: "title")
        #expect(await eventually { recorder.sent.contains { $0.data["row_id"] == "r_1" && $0.data["field"] == "title" } })
        let count = recorder.sent.count
        presence.stop()
        #expect(await eventually { recorder.sent.last?.data["left"] == true })
        try await Task.sleep(for: .milliseconds(120))
        #expect(recorder.sent.count == count + 1, "no heartbeats after stop")
    }

    @Test func tracksOtherPeopleAndExpiresThem() {
        let presence = ListPresence(listID: "l_1", myUserID: "u_me", timeout: .seconds(60)) { _, _, _ in }
        presence.receive(RealtimeEvent(channel: "list/l_1/presence", type: "presence",
                                       data: ["usr": "u_grace", "name": "Grace Hopper", "row_id": "r_2", "field": "status"]))
        presence.receive(RealtimeEvent(channel: "list/l_1/presence", type: "presence", data: ["usr": "u_me", "row_id": "r_3", "field": "title"]))
        presence.receive(RealtimeEvent(channel: "list/l_2/presence", type: "presence", data: ["usr": "u_linus", "row_id": "r_3"]))
        #expect(presence.peers.map(\.id) == ["u_grace"])
        #expect(presence.markers == ["r_2": ["status": "GH"]])
        presence.expire(now: .now + .seconds(61))
        #expect(presence.peers.isEmpty)
        presence.receive(RealtimeEvent(channel: "list/l_1/presence", type: "presence", data: ["usr": "u_grace", "name": "Grace"]))
        presence.receive(RealtimeEvent(channel: "list/l_1/presence", type: "presence", data: ["usr": "u_grace", "left": true]))
        #expect(presence.peers.isEmpty)
    }

    @Test func windowPublishesThroughTheSessionTransport() async throws {
        let mock = MockInterlinedList()
        let session = try await signedIn(mock)
        let list = try await readingLog(session)
        let model = ListWindowModel(listID: list.id)
        await model.load(session)
        model.connect(session)
        #expect(await eventually { mock.realtime.requestedChannels.contains("list/\(list.id)") })
        #expect(await eventually { mock.realtime.published.contains { $0.channel == "list/\(list.id)/presence" && $0.type == "presence" } })
        model.disconnect()
        #expect(await eventually { !mock.realtime.requestedChannels.contains("list/\(list.id)") })
    }
}
