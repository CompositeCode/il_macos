import Foundation
import ILAPI

/// The InterlinedList realtime connection over AWS AppSync Events (Realtime guide; SPECIFICATION.md 3.3).
///
/// One socket per signed-in account, shared by every window. Events are hints: listeners re-fetch
/// over REST. After every (re)connect a `realtime.connected` event is emitted so surfaces catch up.
public actor AppSyncRealtime: RealtimeTransport {
    private let client: Client
    private let session: URLSession
    private let eventStream = Broadcaster<RealtimeEvent>()
    private let stateStream = Broadcaster<RealtimeState>()

    private var requested: Set<String> = []
    private var ticket: Schemas.RealtimeTicket?
    private var socket: URLSessionWebSocketTask?
    private var runTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var subscriptionIDs: [String: String] = [:]
    private var ended = false
    private var keepAliveTimeout: TimeInterval = 300

    public init(client: Client, session: URLSession = .shared) {
        self.client = client
        self.session = session
    }

    nonisolated public func events() -> AsyncStream<RealtimeEvent> { eventStream.stream() }
    nonisolated public func states() -> AsyncStream<RealtimeState> { stateStream.stream() }

    public func connect(channels: Set<String>) async {
        guard !ended else { return }
        let changed = channels != requested
        requested = channels
        if runTask == nil {
            runTask = Task { await self.run() }
        } else if changed {
            // A new ticket must cover the new channels; resubscribe on the same socket.
            await refreshTicket()
            await resubscribe()
        }
    }

    public func disconnect() async {
        runTask?.cancel()
        runTask = nil
        refreshTask?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        stateStream.yield(.disconnected)
    }

    public func publish(channel: String, type: String, data: JSONValue) async {
        guard let socket, let ticket, ticket.publish.contains(channel) else { return }
        let event = JSONValue.object(["type": .string(type), "data": data]).jsonString()
        let message: JSONValue = .object([
            "type": .string("publish"),
            "id": .string(UUID().uuidString),
            "channel": .string(RealtimeChannel.wireName(channel)),
            "events": .array([.string(event)]),
            "authorization": authorization(ticket.ticket),
        ])
        try? await socket.send(.string(message.jsonString()))
    }

    // MARK: - Connection loop

    private func run() async {
        var backoff: TimeInterval = 0.5
        var failedHandshakes = 0
        while !Task.isCancelled && !ended {
            stateStream.yield(.connecting)
            do {
                try await openSocket()
                backoff = 0.5
                failedHandshakes = 0
                stateStream.yield(.connected)
                eventStream.yield(RealtimeEvent(channel: "", type: "realtime.connected"))
                try await receiveLoop()
            } catch let error as ILError where error.status == 401 || error.code == "standing_suspended" {
                end(reason: error.code ?? "unauthenticated")
                return
            } catch {
                failedHandshakes += socket == nil ? 1 : 0
            }
            socket?.cancel(with: .abnormalClosure, reason: nil)
            socket = nil
            refreshTask?.cancel()
            stateStream.yield(.disconnected)
            if failedHandshakes >= 5 { return }
            let jitter = Double.random(in: 0...(backoff / 2))
            try? await Task.sleep(for: .seconds(backoff + jitter))
            backoff = min(backoff * 2, 30)
        }
    }

    private func openSocket() async throws {
        let ticket = try await fetchTicket()
        self.ticket = ticket
        guard let endpoint = ticket.endpoint.flatMap(URL.init(string:)),
              let host = ticket.httpEndpoint.flatMap(URL.init(string:))?.host() else {
            throw ILError(kind: .unexpected, message: "The realtime ticket had no endpoint.")
        }
        let header = JSONValue.object(["host": .string(host), "Authorization": .string(ticket.connectTicket)])
        let encoded = Data(header.jsonString().utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let task = session.webSocketTask(with: endpoint, protocols: ["aws-appsync-event-ws", "header-\(encoded)"])
        socket = task
        task.resume()
        try await task.send(.string(#"{"type":"connection_init"}"#))
        // Wait for connection_ack.
        while true {
            let message = try await receiveJSON(task)
            switch message["type"]?.stringValue {
            case "connection_ack":
                if let timeout = message["connectionTimeoutMs"]?.intValue { keepAliveTimeout = TimeInterval(timeout) / 1000 }
                subscriptionIDs = [:]
                await resubscribe()
                scheduleTicketRefresh(expiresIn: ticket.expiresIn)
                return
            case "connection_error", "error":
                throw ILError(kind: .unexpected, message: "Realtime connection refused.")
            default:
                continue
            }
        }
    }

    private func receiveLoop() async throws {
        guard let socket else { return }
        while !Task.isCancelled {
            let message = try await withTimeout(keepAliveTimeout) { try await self.receiveJSON(socket) }
            switch message["type"]?.stringValue {
            case "data":
                guard let id = message["id"]?.stringValue,
                      let wire = subscriptionIDs.first(where: { $0.value == id })?.key,
                      let text = message["event"]?.stringValue,
                      let event = JSONValue.parse(text),
                      let type = event["type"]?.stringValue else { continue }
                let delivered = RealtimeEvent(
                    channel: RealtimeChannel.appName(wire), type: type,
                    // Client-published events such as `presence` are flat (`usr`, `row_id`, `field` beside `type`).
                    id: event["id"]?.stringValue, data: event["data"] ?? event
                )
                if type == "session.revoked" {
                    eventStream.yield(delivered)
                    end(reason: delivered.data?["reason"]?.stringValue ?? "signed_out")
                    return
                }
                eventStream.yield(delivered)
            case "ka":
                continue
            case "subscribe_error":
                // The ticket doesn't cover a channel: don't retry in a loop (Realtime guide).
                continue
            default:
                continue
            }
        }
    }

    // MARK: - Tickets and subscriptions

    private func fetchTicket() async throws -> Schemas.RealtimeTicket {
        do {
            return try await client.postRealtimeTicket(body: .json(.init(channels: Array(requested).sorted())))
                .ok.body.json
        } catch {
            throw ILError.from(error)
        }
    }

    private func refreshTicket() async {
        guard socket != nil else { return }
        do {
            ticket = try await fetchTicket()
            scheduleTicketRefresh(expiresIn: ticket?.expiresIn ?? 60)
        } catch let error as ILError where error.status == 401 || error.code == "standing_suspended" {
            end(reason: error.code ?? "unauthenticated")
        } catch {
            refreshTask = Task {
                try? await Task.sleep(for: .seconds(10))
                await self.refreshTicket()
            }
        }
    }

    /// Refresh 20 seconds before expiry on a monotonic clock, without reconnecting.
    private func scheduleTicketRefresh(expiresIn: Int) {
        refreshTask?.cancel()
        let delay = max(Double(expiresIn) - 20, 5)
        refreshTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self.refreshTicket()
        }
    }

    private func resubscribe() async {
        guard let socket, let ticket else { return }
        for channel in ticket.channels {
            let wire = RealtimeChannel.wireName(channel)
            guard subscriptionIDs[wire] == nil else { continue }
            let id = UUID().uuidString
            subscriptionIDs[wire] = id
            let message: JSONValue = .object([
                "type": .string("subscribe"),
                "id": .string(id),
                "channel": .string(wire),
                "authorization": authorization(ticket.ticket),
            ])
            try? await socket.send(.string(message.jsonString()))
        }
    }

    private func authorization(_ token: String) -> JSONValue {
        let host = ticket?.httpEndpoint.flatMap(URL.init(string:))?.host() ?? ""
        return .object(["host": .string(host), "Authorization": .string(token)])
    }

    private func end(reason: String) {
        ended = true
        refreshTask?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        stateStream.yield(.ended(reason: reason))
    }

    // MARK: - Helpers

    private func receiveJSON(_ task: URLSessionWebSocketTask) async throws -> JSONValue {
        switch try await task.receive() {
        case .string(let text): return JSONValue.parse(text) ?? .null
        case .data(let data): return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        @unknown default: return .null
        }
    }

    private func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw URLError(.timedOut)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}
