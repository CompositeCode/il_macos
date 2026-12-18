import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Request fields the generated client can't express, merged into the outgoing JSON body.
///
/// swift-openapi-generator drops some request properties from the vendored contract (an `anyOf`
/// that includes `null` or `{}`, such as a share link's `expires_at` or a comment's `anchor`), and a
/// generated `String?` can't send an explicit `null` (moving a document or folder to the top level).
/// Services wrap the call in `withBodyPatch` and `ContractShimMiddleware` adds the fields on the wire.
enum RequestBodyPatch {
    @TaskLocal static var fields: [String: JSONValue]?
}

/// The raw JSON of responses, for keys the generated types drop on decode (a field's `visibility`,
/// a view's `config.filter`: both an anyOf with null).
final class RawResponseCapture: @unchecked Sendable {
    @TaskLocal static var current: RawResponseCapture?
    private let lock = NSLock()
    private var bodies: [JSONValue] = []

    func append(_ value: JSONValue) { lock.withLock { bodies.append(value) } }
    /// The last captured JSON response body.
    var last: JSONValue? { lock.withLock { bodies.last } }
}

/// Runs `work` and also returns the raw JSON body of the (last) response it received.
func withRawResponse<T>(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> T) async throws -> (T, JSONValue?) {
    let capture = RawResponseCapture()
    let result = try await RawResponseCapture.$current.withValue(capture, operation: work, isolation: isolation)
    return (result, capture.last)
}

/// Runs `work` with `fields` merged into the JSON body of the request it sends.
func withBodyPatch<T>(_ fields: [String: JSONValue], isolation: isolated (any Actor)? = #isolation,
                      _ work: () async throws -> T) async throws -> T {
    try await RequestBodyPatch.$fields.withValue(fields, operation: work, isolation: isolation)
}

/// Applies `RequestBodyPatch`, and accepts the HTML export's `text/html` body, which the contract
/// only documents as `text/markdown` (the generated client would otherwise refuse it).
public struct ContractShimMiddleware: ClientMiddleware {
    public init() {}

    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var body = body
        if let extra = RequestBodyPatch.fields, !extra.isEmpty {
            var object: [String: JSONValue] = [:]
            if let body {
                let data = try await Data(collecting: body, upTo: 8 * 1_048_576)
                object = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue ?? [:]
            }
            for (key, value) in extra { object[key] = value }
            body = HTTPBody(try JSONEncoder().encode(JSONValue.object(object)))
        }
        // The runtime percent-encodes header values (`W/"3"` → `W%2F%223%22`), which isn't a valid
        // ETag; send `If-Match` as written.
        var request = request
        if let ifMatch = request.headerFields[.ifMatch], ifMatch.contains("%"), let decoded = ifMatch.removingPercentEncoding {
            request.headerFields[.ifMatch] = decoded
        }
        var (response, responseBody) = try await next(request, body, baseURL)
        if let capture = RawResponseCapture.current, let received = responseBody,
           response.headerFields[.contentType]?.contains("json") ?? false {
            let data = try await Data(collecting: received, upTo: 16 * 1_048_576)
            if let value = try? JSONDecoder().decode(JSONValue.self, from: data) { capture.append(value) }
            responseBody = HTTPBody(data)
        }
        if operationID == "getDocumentsIdExport",
           let type = response.headerFields[.contentType], type.hasPrefix("text/html") {
            response.headerFields[.contentType] = "text/markdown; charset=utf-8"
        }
        return (response, responseBody)
    }
}
