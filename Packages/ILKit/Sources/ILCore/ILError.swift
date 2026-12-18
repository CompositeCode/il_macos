import Foundation
import HTTPTypes
import ILAPI
import OpenAPIRuntime

/// One error type for the whole app, built from the API's `{error: {code, message, details}}`
/// envelope (Errors guide) or from transport failures.
public struct ILError: Error, Equatable, Sendable, LocalizedError {
    public enum Kind: Equatable, Sendable {
        case api(status: Int, code: String)
        case offline
        case decoding
        case unexpected
    }

    public var kind: Kind
    public var message: String
    /// `details.fields` for validation errors: field path → message.
    public var fields: [String: String]
    public var retryAfter: TimeInterval?
    /// Developer detail (never shown to people): the underlying decoding or transport error.
    public var debugDetail: String?
    /// The envelope's raw `details` (for example `conflicts` and `current` on `version_conflict`).
    public var details: JSONValue?

    public init(kind: Kind, message: String, fields: [String: String] = [:], retryAfter: TimeInterval? = nil, debugDetail: String? = nil) {
        self.kind = kind
        self.message = message
        self.fields = fields
        self.retryAfter = retryAfter
        self.debugDetail = debugDetail
    }

    public var errorDescription: String? { message }

    public var code: String? {
        if case .api(_, let code) = kind { return code }
        return nil
    }

    public var status: Int? {
        if case .api(let status, _) = kind { return status }
        return nil
    }

    // Well-known codes (Errors guide, SPECIFICATION.md 3.2).
    public var isUnauthenticated: Bool { code == "unauthenticated" }
    public var isSubscriptionRequired: Bool { code == "subscription_required" }
    public var isPlatformSessionRequired: Bool { code == "platform_session_required" }
    public var isPlanRequired: Bool { code == "plan_required" }
    public var isReauthenticationRequired: Bool { code == "reauthentication_required" }
    public var isVersionConflict: Bool { code == "version_conflict" }
    public var isRateLimited: Bool { status == 429 }

    /// Unwraps the generated client's `ClientError` so callers always see an `ILError`.
    public static func from(_ error: any Error) -> ILError {
        if let error = error as? ILError { return error }
        if let client = error as? ClientError { return from(client.underlyingError) }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost:
                return ILError(kind: .offline, message: "You're offline. Showing what was saved on this Mac.")
            default:
                return ILError(kind: .unexpected, message: url.localizedDescription)
            }
        }
        if error is DecodingError {
            return ILError(kind: .decoding, message: "InterlinedList sent something this version of the app doesn't understand.",
                           debugDetail: String(describing: error))
        }
        return ILError(kind: .unexpected, message: error.localizedDescription)
    }

    static func fromEnvelope(status: Int, data: Data, retryAfter: TimeInterval?) -> ILError {
        if let envelope = try? JSONDecoder().decode(Schemas._Error.self, from: data) {
            var fields: [String: String] = [:]
            // `details.fields` is a map (`{path: message}`) on validation errors and a list
            // (`[{field|path, code, message}]`) on some others, such as `dm_not_allowed`.
            if let details = try? JSONDecoder().decode(JSONValue.self, from: data)["error"]?["details"]?["fields"] {
                if let map = details.objectValue {
                    for (key, value) in map { fields[key] = value.stringValue ?? value["message"]?.stringValue ?? value.jsonString() }
                } else if let list = details.arrayValue {
                    for item in list {
                        let key = item["field"]?.stringValue ?? item["path"]?.stringValue ?? item["code"]?.stringValue ?? "_"
                        fields[key] = item["message"]?.stringValue ?? item["code"]?.stringValue ?? ""
                    }
                }
            }
            var error = ILError(
                kind: .api(status: status, code: envelope.error.code),
                message: envelope.error.message,
                fields: fields,
                retryAfter: retryAfter
            )
            error.details = (try? JSONDecoder().decode(JSONValue.self, from: data))?["error"]?["details"]
            return error
        }
        return ILError(
            kind: .api(status: status, code: "http_\(status)"),
            message: HTTPResponse.Status(code: status).reasonPhrase,
            retryAfter: retryAfter
        )
    }
}

/// Turns every non-2xx response into a thrown `ILError`, so call sites can use the generated
/// `.ok` accessors without switching over each operation's documented error cases.
public struct ErrorMappingMiddleware: ClientMiddleware {
    public init() {}

    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard response.status.kind != .successful else { return (response, responseBody) }
        var data = Data()
        if let responseBody {
            data = try await Data(collecting: responseBody, upTo: 1_048_576)
        }
        let retryAfter = response.headerFields[.retryAfter].flatMap(TimeInterval.init)
        throw ILError.fromEnvelope(status: response.status.code, data: data, retryAfter: retryAfter)
    }
}
