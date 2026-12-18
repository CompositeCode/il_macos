import Foundation
import ILMock
import Testing
import UniformTypeIdentifiers
@testable import ILCore

/// Send to… by drag and drop (SPECIFICATION.md 12): what a drag carries, how drops merge into one source,
/// where they can't go, and that a dropped source sends into the preselected list.
@MainActor
struct SendDragTests {
    let mock = MockInterlinedList()

    @Test func dropsMergeIntoOneSourceOfTheFirstKind() {
        #expect(SendDragItem.source(merging: [.message("m_1"), .message("m_2"), .message("m_1")]) == .messages(["m_1", "m_2"]))
        #expect(SendDragItem.source(merging: [.row("r_1", listID: "l_1"), .row("r_2", listID: "l_1"), .row("r_9", listID: "l_9")])
                == .rows(listID: "l_1", ids: ["r_1", "r_2"]), "rows from another list are left out")
        #expect(SendDragItem.source(merging: [.list("l_1"), .message("m_1")]) == .lists(["l_1"]))
        #expect(SendDragItem.source(merging: []) == nil)
    }

    @Test func aListOrItsRowsCantBeDroppedOnItself() {
        #expect(!SendSource.lists(["l_1"]).canDrop(into: .intoList(id: "l_1")))
        #expect(SendSource.lists(["l_1"]).canDrop(into: .intoList(id: "l_2")))
        #expect(!SendSource.rows(listID: "l_1", ids: ["r_1"]).canDrop(into: .intoList(id: "l_1")))
        #expect(SendSource.rows(listID: "l_1", ids: ["r_1"]).canDrop(into: .intoDocument(id: "d_1", afterHeading: nil)))
        #expect(SendSource.messages(["m_1"]).canDrop(into: .intoList(id: "l_1")))
    }

    @Test func appKitDragDataMatchesTheTransferRepresentation() async throws {
        let item = SendDragItem.row("r_1", listID: "l_1")
        if #available(macOS 15.2, *) {
            let exported = try await item.exported(as: .interlinedListSendItem)
            #expect(try JSONDecoder().decode(SendDragItem.self, from: exported) == item)
            #expect(try await SendDragItem(importing: item.pasteboardData(), contentType: .interlinedListSendItem) == item,
                    "SwiftUI drop targets read the grid's AppKit drag data")
        }
        #expect(try JSONDecoder().decode(SendDragItem.self, from: item.pasteboardData()) == item)
    }

    @Test func droppedMessagesSendIntoThePreselectedList() async throws {
        let manager = AccountManager(environment: mock.environment())
        _ = try await manager.signIn(email: MockAccounts.ada, password: MockAccounts.password)
        let session = try #require(manager.active)
        let message = try #require(try await session.messages.timeline(.everything).items.first)
        let reading = try #require(try await session.lists.lists().first { $0.title == "Reading log" })
        let source = try #require(SendDragItem.source(merging: [.message(message.id)]))
        let destination = SendDestination.intoList(id: reading.id)
        #expect(source.canDrop(into: destination))
        let preview = try await session.sendTo.preview(source, to: destination)
        let result = try await session.sendTo.commit(source, to: destination, preview: preview)
        #expect(!result.appendedRowIDs.isEmpty)
    }
}
