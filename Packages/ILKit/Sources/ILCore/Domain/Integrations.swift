import Foundation
import ILAPI

/// A connected cross-posting or GitHub account. Managed on the website (D-6); used here for
/// cross-post targets and GitHub-backed lists.
public struct IntegrationItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var platform: String
    public var handle: String?
    public var display: String?
    public var health: String
    public var isDefault: Bool
    public var charLimit: Int?
    enum CodingKeys: String, CodingKey {
        case id, platform, handle, display, health, isDefault = "is_default", charLimit = "char_limit"
    }

    public init(_ value: some Encodable) throws { self = try Remap.decode(IntegrationItem.self, from: value) }

    public var isCrossPostTarget: Bool { platform != "github" }
    public var title: String { "\(platform.capitalized) \(display ?? handle ?? "")" }
}

/// One network's split of a message ("auto-threads as N parts").
public struct SplitTarget: Hashable, Sendable {
    public var accountID: String?
    public var platform: String
    public var limit: Int
    public var partCount: Int
}

public struct IntegrationService: Sendable {
    let client: Client

    public init(client: Client) { self.client = client }

    public func list() async throws -> [IntegrationItem] {
        try await api { try await client.getIntegrations().ok.body.json.data.map(IntegrationItem.init) }
    }

    /// The server's own splitting rules (`POST /v1/messages:split-preview`, #542).
    public func splitPreview(content: String, accountIDs: [String]) async throws -> [SplitTarget] {
        try await api {
            let result = try await client.postMessagesSplitPreview(body: .json(.init(accountIds: accountIDs, content: content))).ok.body.json
            return result.targets.map {
                SplitTarget(accountID: $0.accountId, platform: $0.platform.rawValue, limit: $0.limit, partCount: $0.partCount)
            }
        }
    }
}

public extension Session {
    var integrations: IntegrationService { IntegrationService(client: client) }
}
