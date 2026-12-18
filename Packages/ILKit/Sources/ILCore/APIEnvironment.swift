import Foundation
import ILAPI
import OpenAPIRuntime
import OpenAPIURLSession

/// Everything that differs between talking to production and running against the
/// in-process mock used by end-to-end tests (SPECIFICATION.md 18).
public struct APIEnvironment: Sendable {
    public var baseURL: URL
    public var transport: any ClientTransport
    public var credentials: any CredentialStore
    public var realtime: @Sendable (_ client: Client, _ tokens: TokenProvider) -> any RealtimeTransport
    public var appVersion: String
    public var build: String
    public var isMock: Bool
    /// Uploads a file to a presigned POST (`upload.url` + `upload.fields`, file last).
    public var uploader: MediaUploader = .urlSession

    public init(
        baseURL: URL,
        transport: any ClientTransport,
        credentials: any CredentialStore,
        realtime: @escaping @Sendable (_ client: Client, _ tokens: TokenProvider) -> any RealtimeTransport,
        appVersion: String,
        build: String,
        isMock: Bool
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.credentials = credentials
        self.realtime = realtime
        self.appVersion = appVersion
        self.build = build
        self.isMock = isMock
    }

    /// Production: `https://interlinedlist.com`, the Keychain, and AppSync Events realtime.
    public static func live(
        baseURL: URL = URL(string: "https://interlinedlist.com")!,
        appVersion: String,
        build: String
    ) -> APIEnvironment {
        APIEnvironment(
            baseURL: baseURL,
            transport: URLSessionTransport(),
            credentials: KeychainCredentialStore(),
            realtime: { client, _ in AppSyncRealtime(client: client) },
            appVersion: appVersion,
            build: build,
            isMock: false
        )
    }

    /// A client without credentials, for sign-in, sign-up, password reset and token refresh.
    public func publicClient() -> Client {
        Client(
            serverURL: baseURL,
            configuration: Self.configuration,
            transport: transport,
            middlewares: [ErrorMappingMiddleware(), UserAgentMiddleware(appVersion: appVersion, build: build)]
        )
    }

    /// A client for one signed-in account.
    public func client(tokens: TokenProvider) -> Client {
        Client(
            serverURL: baseURL,
            configuration: Self.configuration,
            transport: transport,
            middlewares: [
                ErrorMappingMiddleware(),
                AuthMiddleware(tokens: tokens),
                UserAgentMiddleware(appVersion: appVersion, build: build),
                ContractShimMiddleware(),
            ]
        )
    }

    /// Dates arrive with or without fractional seconds, so decode both.
    static let configuration = Configuration(dateTranscoder: LenientISO8601DateTranscoder())

    /// Exchanges a refresh token for a new pair (single use; SPECIFICATION.md 3.2).
    public func refresh(_ refreshToken: String) async throws -> TokenPair {
        let result = try await publicClient()
            .postAuthRefresh(body: .json(.init(refreshToken: refreshToken)))
            .ok.body.json
        return TokenPair(
            accessToken: result.token,
            refreshToken: result.refreshToken,
            expiresAt: ISO8601.date(result.expiresAt) ?? .now.addingTimeInterval(30 * 24 * 3600)
        )
    }
}

/// The API sends timestamps as ISO 8601 strings, with or without fractional seconds.
public enum ISO8601 {
    public static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        if let date = try? Date(string, strategy: .iso8601) { return date }
        return try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    public static func string(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// Accepts ISO 8601 timestamps with or without fractional seconds; writes them with.
public struct LenientISO8601DateTranscoder: DateTranscoder {
    public init() {}

    public func encode(_ date: Date) throws -> String { ISO8601.string(date) }

    public func decode(_ string: String) throws -> Date {
        guard let date = ISO8601.date(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected an ISO 8601 date, got \(string)."))
        }
        return date
    }
}
