import Foundation
import ILCore
import ILDocModel
import Observation

/// y-protocols awareness updates: `varUint(count)`, then per client `varUint(clientID)`,
/// `varUint(clock)`, `varString(JSON state or "null")`. Not in yffi, so implemented here.
public enum AwarenessCodec {
    public struct Entry: Equatable, Sendable {
        public var clientID: UInt64
        public var clock: UInt64
        /// The state as JSON text; nil when the client left (`null`).
        public var stateJSON: String?
        public init(clientID: UInt64, clock: UInt64, stateJSON: String?) {
            self.clientID = clientID; self.clock = clock; self.stateJSON = stateJSON
        }
    }

    public static func encode(_ entries: [Entry]) -> Data {
        var data = Data()
        Lib0.writeVarUint(UInt64(entries.count), to: &data)
        for entry in entries {
            Lib0.writeVarUint(entry.clientID, to: &data)
            Lib0.writeVarUint(entry.clock, to: &data)
            Lib0.writeVarString(entry.stateJSON ?? "null", to: &data)
        }
        return data
    }

    public static func decode(_ data: Data) throws -> [Entry] {
        var reader = Lib0.Reader(data)
        let count = try reader.varUint()
        return try (0..<count).map { _ in
            let client = try reader.varUint()
            let clock = try reader.varUint()
            let json = try reader.varString()
            return Entry(clientID: client, clock: clock, stateJSON: json == "null" ? nil : json)
        }
    }
}

/// Cursors and selections of everyone in the document (spec 7.3 step 4).
///
/// Publishes `{user: {name, color}, cursor?: {anchor, head}}` (Yjs relative positions, the
/// y-prosemirror format) to `doc/{id}/awareness` at most once per `minimumInterval` (1 s), keeping
/// well under the 120 publishes per minute limit; answers a newcomer with our state; removes our
/// state on close; forgets peers silent for `timeout` (30 s, as y-protocols does).
@MainActor
@Observable
public final class DocumentAwareness {
    public struct Peer: Identifiable, Equatable, Sendable {
        public var id: UInt64
        public var name: String
        public var color: String
        public var anchorJSON: String?
        public var headJSON: String?
        public var clock: UInt64
        public var lastSeen: ContinuousClock.Instant
    }

    public typealias Publisher = @MainActor (_ channel: String, _ type: String, _ data: ILCore.JSONValue) async -> Void

    public let channel: String
    public let clientID: UInt64
    public private(set) var peers: [UInt64: Peer] = [:]
    public private(set) var publishCount = 0

    @ObservationIgnored private let user: (name: String, color: String)
    @ObservationIgnored private let publisher: Publisher
    @ObservationIgnored private let minimumInterval: Duration
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var localClock: UInt64 = 0
    @ObservationIgnored private var cursor: (anchor: String, head: String)?
    @ObservationIgnored private var lastPublish: ContinuousClock.Instant?
    @ObservationIgnored private var trailing: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private let heartbeat: Duration
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?

    public init(documentID: String, clientID: UInt64, userName: String, color: String,
                minimumInterval: Duration = .seconds(1), timeout: Duration = .seconds(30), heartbeat: Duration = .seconds(15),
                publisher: @escaping Publisher) {
        channel = "doc/\(documentID)/awareness"
        self.clientID = clientID
        user = (userName, color)
        self.publisher = publisher
        self.minimumInterval = minimumInterval
        self.timeout = timeout
        self.heartbeat = heartbeat
    }

    /// Publishes our presence (no cursor yet), then renews it every `heartbeat` (15 s): y-protocols
    /// clients drop a peer they haven't heard from for 30 s.
    public func start() {
        schedulePublish()
        heartbeatTask?.cancel()
        let interval = heartbeat
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                self.expire()
                self.schedulePublish()
            }
        }
    }

    /// The local selection moved (relative positions from `YrsDocument.anchorJSON`).
    public func setCursor(anchorJSON: String?, headJSON: String?) {
        guard !closed else { return }
        if let anchorJSON, let headJSON { cursor = (anchorJSON, headJSON) } else { cursor = nil }
        schedulePublish()
    }

    /// Removes our state for everyone (window closed).
    public func stop() async {
        closed = true
        trailing?.cancel()
        heartbeatTask?.cancel()
        localClock += 1
        let update = AwarenessCodec.encode([.init(clientID: clientID, clock: localClock, stateJSON: nil)])
        await send(update)
    }

    /// The JSON state we publish.
    var stateJSON: String {
        var object: [String: Any] = ["user": ["name": user.name, "color": user.color]]
        if let cursor,
           let anchor = try? JSONSerialization.jsonObject(with: Data(cursor.anchor.utf8)),
           let head = try? JSONSerialization.jsonObject(with: Data(cursor.head.utf8)) {
            object["cursor"] = ["anchor": anchor, "head": head]
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func schedulePublish() {
        guard !closed else { return }
        let now = clock.now
        if let lastPublish, now - lastPublish < minimumInterval {
            // Throttled: one trailing publish carries the latest state.
            guard trailing == nil else { return }
            let wait = minimumInterval - (now - lastPublish)
            trailing = Task { [weak self] in
                try? await Task.sleep(for: wait)
                guard let self, !Task.isCancelled else { return }
                self.trailing = nil
                await self.publishNow()
            }
            return
        }
        lastPublish = now
        Task { await publishNow(stamped: true) }
    }

    private func publishNow(stamped: Bool = false) async {
        guard !closed else { return }
        if !stamped { lastPublish = clock.now }
        localClock += 1
        await send(AwarenessCodec.encode([.init(clientID: clientID, clock: localClock, stateJSON: stateJSON)]))
    }

    private func send(_ update: Data) async {
        publishCount += 1
        await publisher(channel, "awareness", ["update": .string(update.base64EncodedString()), "client": .number(Double(clientID))])
    }

    /// An `awareness` event from someone else.
    public func receive(_ event: RealtimeEvent) {
        guard let base64 = event.data?["update"]?.stringValue, let data = Data(base64Encoded: base64),
              let entries = try? AwarenessCodec.decode(data) else { return }
        var newcomer = false
        for entry in entries where entry.clientID != clientID {
            if let known = peers[entry.clientID], known.clock >= entry.clock { continue }
            guard let json = entry.stateJSON, let state = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                peers[entry.clientID] = nil
                continue
            }
            if peers[entry.clientID] == nil { newcomer = true }
            let user = state["user"] as? [String: Any]
            let cursor = state["cursor"] as? [String: Any]
            func text(_ value: Any?) -> String? {
                guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return nil }
                return String(decoding: data, as: UTF8.self)
            }
            peers[entry.clientID] = Peer(id: entry.clientID, name: user?["name"] as? String ?? "Someone",
                                         color: user?["color"] as? String ?? "#888888",
                                         anchorJSON: text(cursor?["anchor"]), headJSON: text(cursor?["head"]),
                                         clock: entry.clock, lastSeen: clock.now)
        }
        if newcomer { schedulePublish() }
    }

    /// Drops peers that haven't been heard from within `timeout`.
    public func expire() {
        let now = clock.now
        peers = peers.filter { now - $0.value.lastSeen < timeout }
    }
}
