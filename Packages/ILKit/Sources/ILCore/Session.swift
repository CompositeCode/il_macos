import Foundation
import ILAPI
import Observation

/// One signed-in account: its API client, profile, capabilities, settings and realtime connection.
@MainActor
@Observable
public final class Session: Identifiable {
    public nonisolated let id: String
    public let client: Client
    public let tokens: TokenProvider
    public let realtime: any RealtimeTransport
    public let uploader: MediaUploader
    public let hub = RealtimeHub()

    public private(set) var me: Schemas.Me
    public private(set) var capabilities: Schemas.Capabilities?
    public private(set) var plan: Schemas.PlanStatus?
    public private(set) var settings: Schemas.Settings?
    public private(set) var realtimeState: RealtimeState = .disconnected
    /// Set when `session.revoked`, `subscription_required` or a refused ticket ends the session.
    public private(set) var endedReason: String?

    @ObservationIgnored private var pumps: [Task<Void, Never>] = []
    @ObservationIgnored private var requestedChannels: [String: Set<String>] = [:]

    public init(me: Schemas.Me, client: Client, tokens: TokenProvider, realtime: any RealtimeTransport, uploader: MediaUploader = .urlSession) {
        self.id = me.id
        self.uploader = uploader
        self.me = me
        self.client = client
        self.tokens = tokens
        self.realtime = realtime
    }

    public var handle: String { me.handle }
    public var needsTermsAcceptance: Bool { me.needsTermsAcceptance }
    public var needsHandle: Bool { me.needsHandle }

    /// `can.<action>` from capabilities; allowed until capabilities have loaded.
    public func can(_ action: KeyPath<Schemas.Capabilities.CanPayload, Bool>) -> Bool {
        capabilities?.can[keyPath: action] ?? true
    }

    /// Why an action is denied (`plan_required`, `email_unverified`, `limit_reached`, …), keyed by
    /// the API's action name (for example `"post_message"`).
    public func denial(_ action: String) -> String? { denials[action] }

    @ObservationIgnored private var denials: [String: String] = [:]

    /// Organizations from capabilities (D-24): org controls appear only when this isn't empty.
    public var organizations: [Schemas.Capabilities.OrgsPayloadPayload] { capabilities?.orgs ?? [] }

    // MARK: - Loading

    public func start() async {
        await reload()
        await startRealtime()
    }

    public func reload() async {
        async let me = try? client.getMe().ok.body.json
        async let capabilities = try? client.getMeCapabilities().ok.body.json
        async let plan = try? client.getMePlan().ok.body.json
        async let settings = try? client.getMeSettings().ok.body.json
        if let value = await me { self.me = value }
        if let value = await capabilities {
            self.capabilities = value
            if let data = try? JSONEncoder().encode(value.denials) {
                denials = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
            }
        }
        if let value = await plan { self.plan = value }
        if let value = await settings { self.settings = value }
    }

    public func replaceMe(_ me: Schemas.Me) { self.me = me }
    public func replaceSettings(_ settings: Schemas.Settings) { self.settings = settings }

    /// Requests extra realtime channels for a window (`list/…`, `doc/…`, `dm/…`); the union of all
    /// windows' requests is sent with the ticket (≤ 50).
    public func requestChannels(_ channels: Set<String>, for owner: String) {
        requestedChannels[owner] = channels
        let union = requestedChannels.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let limited = Set(union.sorted().prefix(50))
        let transport = realtime
        Task { await transport.connect(channels: limited) }
    }

    public func releaseChannels(for owner: String) {
        requestChannels([], for: owner)
        requestedChannels[owner] = nil
    }

    private func startRealtime() async {
        let transport = realtime
        let events = transport.events()
        let states = transport.states()
        pumps.append(Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handleSystemEvent(event)
                self.hub.deliver(event)
            }
        })
        pumps.append(Task { [weak self] in
            for await state in states {
                guard let self else { return }
                self.realtimeState = state
                self.hub.update(state)
                if case .ended(let reason) = state { self.endedReason = reason }
            }
        })
        await transport.connect(channels: [])
    }

    private func handleSystemEvent(_ event: RealtimeEvent) {
        switch event.type {
        case "capabilities.changed", "access.lapsed", "orgs.changed":
            Task { await reload() }
        case "session.revoked":
            endedReason = event.data?["reason"]?.stringValue ?? "signed_out"
        default:
            break
        }
    }

    public func stop() async {
        pumps.forEach { $0.cancel() }
        pumps = []
        await realtime.disconnect()
    }
}
