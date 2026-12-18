import Foundation
import ILCore
import Observation

/// Who else has this list open and which cell they're on (SPECIFICATION.md 8.5, Live updates → Presence).
///
/// Publishes `presence {row_id, field}` to `list/<id>/presence` when the cell cursor moves and every
/// `heartbeat` (20 s) while the window is open; `left: true` when it closes. Incoming presence from other
/// people is kept for `timeout` after their last heartbeat.
@MainActor
@Observable
final class ListPresence {
    struct Peer: Identifiable, Hashable {
        var id: String
        var name: String
        var rowID: String?
        var field: String?
        var lastSeen: ContinuousClock.Instant

        var initials: String {
            let words = name.split(separator: " ").prefix(2)
            let letters = words.compactMap(\.first).map(String.init).joined()
            return letters.isEmpty ? String(id.suffix(2)) : letters.uppercased()
        }
    }

    typealias Publisher = @MainActor (_ channel: String, _ type: String, _ data: JSONValue) async -> Void

    let channel: String
    let myUserID: String
    private(set) var peers: [Peer] = []
    @ObservationIgnored private let publisher: Publisher
    @ObservationIgnored private let heartbeat: Duration
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private(set) var focus: (rowID: String?, field: String?) = (nil, nil)
    @ObservationIgnored private(set) var publishedCount = 0

    init(listID: String, myUserID: String, heartbeat: Duration = .seconds(20), timeout: Duration = .seconds(60), publisher: @escaping Publisher) {
        channel = "list/\(listID)/presence"
        self.myUserID = myUserID
        self.heartbeat = heartbeat
        self.timeout = timeout
        self.publisher = publisher
    }

    /// Publishes now, then every heartbeat until `stop()`.
    func start() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.publish()
                self.expire()
                try? await Task.sleep(for: self.heartbeat)
            }
        }
    }

    func stop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        let channel = channel, publisher = publisher
        Task { await publisher(channel, "presence", ["row_id": nil, "field": nil, "left": true]) }
    }

    /// The local cell cursor moved; published at once when it changed.
    func setFocus(rowID: String?, field: String?) {
        guard focus.rowID != rowID || focus.field != field else { return }
        focus = (rowID, field)
        Task { await publish() }
    }

    private func publish() async {
        publishedCount += 1
        await publisher(channel, "presence", ["row_id": .optional(focus.rowID), "field": .optional(focus.field)])
    }

    /// Someone else's presence (flat contract message: `usr`, `name`, `row_id`, `field`, `left`).
    func receive(_ event: RealtimeEvent) {
        guard event.type == "presence", event.channel == channel, let data = event.data,
              let user = data["usr"]?.stringValue, user != myUserID else { return }
        if data["left"]?.boolValue == true {
            peers.removeAll { $0.id == user }
            return
        }
        let peer = Peer(id: user, name: data["name"]?.stringValue ?? user, rowID: data["row_id"]?.stringValue,
                        field: data["field"]?.stringValue, lastSeen: .now)
        if let index = peers.firstIndex(where: { $0.id == user }) { peers[index] = peer } else { peers.append(peer) }
    }

    /// Drops people not heard from within the timeout.
    func expire(now: ContinuousClock.Instant = .now) {
        let fresh = peers.filter { now - $0.lastSeen < timeout }
        if fresh.count != peers.count { peers = fresh }
    }

    /// Row ID → field key → initials, for the grid's cell badges.
    var markers: [String: [String: String]] {
        peers.reduce(into: [:]) { result, peer in
            guard let row = peer.rowID, let field = peer.field else { return }
            result[row, default: [:]][field] = peer.initials
        }
    }
}
