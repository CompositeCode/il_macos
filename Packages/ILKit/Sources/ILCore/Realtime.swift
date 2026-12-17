import Foundation
import ILAPI

/// One realtime event: `{type, id?, data?}` from a channel (Realtime guide).
public struct RealtimeEvent: Sendable, Hashable {
    public var channel: String
    public var type: String
    public var id: String?
    public var data: JSONValue?

    public init(channel: String, type: String, id: String? = nil, data: JSONValue? = nil) {
        self.channel = channel
        self.type = type
        self.id = id
        self.data = data
    }
}

public enum RealtimeState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    /// `session.revoked`, or a refused ticket: don't reconnect (SPECIFICATION.md 3.3, step 9).
    case ended(reason: String)
}

/// The app's view of the realtime connection. `AppSyncRealtime` talks to AWS AppSync Events;
/// the mock API supplies an in-process implementation for tests.
public protocol RealtimeTransport: Sendable {
    /// Connects (or re-subscribes) with these requested `list/…`, `doc/…` and `dm/…` channels.
    /// The user, feed and message channels are always included by the ticket.
    func connect(channels: Set<String>) async
    func disconnect() async
    /// Publishes a client event to a sub-channel in the ticket's `publish` list.
    func publish(channel: String, type: String, data: JSONValue) async
    func events() -> AsyncStream<RealtimeEvent>
    func states() -> AsyncStream<RealtimeState>
}

/// Channel names on the wire replace `_` with `-` (AppSync allows only letters, digits and `-`).
public enum RealtimeChannel {
    public static func wireName(_ channel: String) -> String {
        "/" + channel.replacingOccurrences(of: "_", with: "-")
    }

    public static func appName(_ wire: String) -> String {
        var name = wire.hasPrefix("/") ? String(wire.dropFirst()) : wire
        if name.hasSuffix("/*") { name.removeLast(2) }
        // IDs never contain "-", so every "-" maps back to "_".
        return name.replacingOccurrences(of: "-", with: "_")
    }
}

/// Fans events out to many listeners on the main actor.
@MainActor
public final class RealtimeHub {
    public typealias Listener = @MainActor (RealtimeEvent) -> Void
    private var listeners: [UUID: (prefix: String, listener: Listener)] = [:]
    public private(set) var state: RealtimeState = .disconnected
    public var onStateChange: (@MainActor (RealtimeState) -> Void)?

    public init() {}

    /// Listens for events whose `type` starts with `typePrefix` (e.g. `"dm."` or `"notification."`).
    @discardableResult
    public func listen(_ typePrefix: String = "", _ listener: @escaping Listener) -> UUID {
        let id = UUID()
        listeners[id] = (typePrefix, listener)
        return id
    }

    public func stopListening(_ id: UUID) {
        listeners[id] = nil
    }

    public func deliver(_ event: RealtimeEvent) {
        for (_, entry) in listeners where event.type.hasPrefix(entry.prefix) {
            entry.listener(event)
        }
    }

    public func update(_ state: RealtimeState) {
        self.state = state
        onStateChange?(state)
    }
}

/// Fan-out helper so a transport can hand the same stream to several consumers.
public final class Broadcaster<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]

    public init() {}

    public func stream() -> AsyncStream<Element> {
        AsyncStream { continuation in
            let id = UUID()
            lock.withLock { continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = self.lock.withLock { self.continuations.removeValue(forKey: id) }
            }
        }
    }

    public func yield(_ element: Element) {
        let targets = lock.withLock { Array(continuations.values) }
        for continuation in targets { continuation.yield(element) }
    }
}
