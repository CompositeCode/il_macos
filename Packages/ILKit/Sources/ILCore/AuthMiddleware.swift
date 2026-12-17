import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Supplies and rotates one account's token pair (SPECIFICATION.md 3.2).
///
/// Refresh tokens work once and refreshing ends the old access token immediately, so exactly one
/// refresh runs at a time and the new pair is persisted before anyone uses it.
public actor TokenProvider {
    public typealias Refresh = @Sendable (_ refreshToken: String) async throws -> TokenPair
    public typealias Persist = @Sendable (_ tokens: TokenPair) async -> Void

    private var tokens: TokenPair
    private var inFlight: Task<TokenPair, any Error>?
    private let refresh: Refresh
    private let persist: Persist

    public init(tokens: TokenPair, refresh: @escaping Refresh, persist: @escaping Persist) {
        self.tokens = tokens
        self.refresh = refresh
        self.persist = persist
    }

    public var current: TokenPair { tokens }

    /// The access token to send, refreshing first when it is about to expire.
    public func accessToken() async throws -> String {
        if tokens.needsRefresh() {
            return try await refreshed(after: tokens.accessToken).accessToken
        }
        return tokens.accessToken
    }

    /// Refreshes unless another caller already replaced `staleAccessToken`.
    public func refreshed(after staleAccessToken: String) async throws -> TokenPair {
        if tokens.accessToken != staleAccessToken { return tokens }
        if let inFlight { return try await inFlight.value }
        let refreshToken = tokens.refreshToken
        let task = Task { try await refresh(refreshToken) }
        inFlight = task
        defer { inFlight = nil }
        do {
            let next = try await task.value
            tokens = next
            await persist(next)
            return next
        } catch {
            // Another device-level refresh may have won (it returns 401 unauthenticated);
            // the caller decides whether to sign the account out.
            throw error
        }
    }
}

/// Adds the bearer token and retries once after a refresh on `401 unauthenticated`.
public struct AuthMiddleware: ClientMiddleware {
    let tokens: TokenProvider

    public init(tokens: TokenProvider) {
        self.tokens = tokens
    }

    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        // Bodies are buffered so the request can be replayed after a refresh.
        let bodyData: Data? = if let body { try await Data(collecting: body, upTo: 32 * 1_048_576) } else { nil }
        let access = try await tokens.accessToken()
        var first = request
        first.headerFields[.authorization] = "Bearer \(access)"
        let (response, responseBody) = try await next(first, bodyData.map { HTTPBody($0) }, baseURL)
        guard response.status == .unauthorized else { return (response, responseBody) }

        var data = Data()
        if let responseBody { data = try await Data(collecting: responseBody, upTo: 1_048_576) }
        let error = ILError.fromEnvelope(status: 401, data: data, retryAfter: nil)
        guard error.isUnauthenticated else { return (response, HTTPBody(data)) }

        let renewed = try await tokens.refreshed(after: access)
        var retry = request
        retry.headerFields[.authorization] = "Bearer \(renewed.accessToken)"
        return try await next(retry, bodyData.map { HTTPBody($0) }, baseURL)
    }
}

/// Sends a descriptive User-Agent on every request (Building a native app guide).
public struct UserAgentMiddleware: ClientMiddleware {
    let value: String

    public init(appVersion: String, build: String) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        value = "InterlinedList-macOS/\(appVersion) (\(build); macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion))"
    }

    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[.userAgent] = value
        return try await next(request, body, baseURL)
    }
}
