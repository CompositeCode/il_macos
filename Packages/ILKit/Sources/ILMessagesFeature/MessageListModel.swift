import Foundation
import ILCore
import Observation

/// A pageable list of messages with in-place updates after actions (timeline, bookmarks, drafts…).
@MainActor
@Observable
public final class MessageListModel {
    public typealias Loader = @MainActor (_ cursor: String?) async throws -> Page<MessageItem>

    public private(set) var items: [MessageItem] = []
    public private(set) var isLoading = false
    public private(set) var hasMore = false
    public var error: ILError?
    /// "N new messages" pill (timeline only).
    public var newCount = 0

    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var loader: Loader

    public init(loader: @escaping Loader) {
        self.loader = loader
    }

    public func replaceLoader(_ loader: @escaping Loader) {
        self.loader = loader
    }

    public func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await loader(nil)
            items = page.items
            cursor = page.nextCursor
            hasMore = page.hasMore
            newCount = 0
            error = nil
        } catch {
            self.error = ILError.from(error)
        }
    }

    public func loadMore() async {
        guard hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await loader(cursor)
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            cursor = page.nextCursor
            hasMore = page.hasMore
        } catch {
            self.error = ILError.from(error)
        }
    }

    public func replace(_ item: MessageItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
    }

    public func insertAtTop(_ item: MessageItem) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
    }

    public func remove(_ id: String) {
        items.removeAll { $0.id == id }
    }

    public func update(_ id: String, _ change: (inout MessageItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
