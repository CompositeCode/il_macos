import CoreTransferable
import Foundation
import UniformTypeIdentifiers

public extension UTType {
    /// Messages, rows or lists being dragged to a list or document to start Send to… (declared in the app's
    /// Info.plist as an exported type).
    static let interlinedListSendItem = UTType(exportedAs: "com.interlinedlist.macos.send-item", conformingTo: .data)
}

/// What a drag carries for Send to… (SPECIFICATION.md 12, "Other ways in"): one message, one row or one list
/// per item. Dropping several items merges those of the first kind into one source.
public struct SendDragItem: Codable, Hashable, Sendable, Transferable {
    public enum Kind: String, Codable, Sendable { case message, row, list }

    public var kind: Kind
    public var id: String
    /// The row's list (rows only).
    public var listID: String?

    public init(kind: Kind, id: String, listID: String? = nil) {
        self.kind = kind
        self.id = id
        self.listID = listID
    }

    public static func message(_ id: String) -> SendDragItem { SendDragItem(kind: .message, id: id) }
    public static func row(_ id: String, listID: String) -> SendDragItem { SendDragItem(kind: .row, id: id, listID: listID) }
    public static func list(_ id: String) -> SendDragItem { SendDragItem(kind: .list, id: id) }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .interlinedListSendItem)
    }

    /// The bytes `CodableRepresentation` uses (JSON), for AppKit drag sources (the grid's rows).
    public func pasteboardData() throws -> Data { try JSONEncoder().encode(self) }

    /// One Send to… source from dropped items: the first item's kind (and list, for rows) wins; others are ignored.
    public static func source(merging items: [SendDragItem]) -> SendSource? {
        guard let first = items.first else { return nil }
        let same = items.filter { $0.kind == first.kind && $0.listID == first.listID }
        var ids: [String] = []
        for item in same where !ids.contains(item.id) { ids.append(item.id) }
        switch first.kind {
        case .message: return .messages(ids)
        case .list: return .lists(ids)
        case .row: return first.listID.map { .rows(listID: $0, ids: ids) }
        }
    }
}

public extension SendSource {
    /// Whether sending this into a destination makes sense from a drop: not a list into itself, not rows into
    /// their own list.
    func canDrop(into destination: SendDestination) -> Bool {
        guard case .intoList(let target) = destination else { return true }
        switch self {
        case .lists(let ids): return !ids.contains(target)
        case .rows(let listID, _): return listID != target
        default: return true
        }
    }
}
