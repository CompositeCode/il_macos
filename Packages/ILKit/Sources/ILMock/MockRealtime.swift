import Foundation
import ILCore

/// A realtime transport the mock API pushes events into (no network).
public final class MockRealtime: RealtimeTransport, @unchecked Sendable {
    private let eventStream = Broadcaster<RealtimeEvent>()
    private let stateStream = Broadcaster<RealtimeState>()
    private let lock = NSLock()
    private var connected = false
    public private(set) var requestedChannels: Set<String> = []
    public private(set) var published: [(channel: String, type: String)] = []

    public init() {}

    public func connect(channels: Set<String>) async {
        let first: Bool = lock.withLock {
            requestedChannels = channels
            defer { connected = true }
            return !connected
        }
        if first {
            stateStream.yield(.connecting)
            stateStream.yield(.connected)
            eventStream.yield(RealtimeEvent(channel: "", type: "realtime.connected"))
        }
    }

    public func disconnect() async {
        lock.withLock { connected = false }
        stateStream.yield(.disconnected)
    }

    public func publish(channel: String, type: String, data: JSONValue) async {
        lock.withLock { published.append((channel, type)) }
    }

    public func events() -> AsyncStream<RealtimeEvent> { eventStream.stream() }
    public func states() -> AsyncStream<RealtimeState> { stateStream.stream() }

    /// Delivers an event as if it arrived on `channel`.
    public func emit(channel: String, type: String, data: JSONValue = [:]) {
        guard lock.withLock({ connected }) else { return }
        eventStream.yield(RealtimeEvent(channel: channel, type: type, data: data))
    }

    /// Ends the session the way `session.revoked` does.
    public func revoke(reason: String = "signed_out") {
        eventStream.yield(RealtimeEvent(channel: "user", type: "session.revoked", data: ["reason": .string(reason), "scope": "all"]))
        stateStream.yield(.ended(reason: reason))
    }
}
