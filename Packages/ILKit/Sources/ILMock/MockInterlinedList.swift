import Foundation
import HTTPTypes
import ILAPI
import ILCore
import OpenAPIRuntime

/// An in-process fake of the InterlinedList API for end-to-end and unit tests.
///
/// It plugs in at the HTTP transport, so the generated client, middlewares (auth, refresh, error
/// mapping) and the app above them all run exactly as they do against production.
public final class MockInterlinedList: ClientTransport, @unchecked Sendable {
    let state = MockState()
    let misc = MockMiscStore()
    let account = MockAccountStore()
    let lists = MockListStore()
    let sendTo = MockSendToStore()
    let docs = MockDocumentStore()
    #if IL_YRS
    /// Per-document Yjs state for `/state` and `/updates` (only when yrs is built).
    let yjs = MockYjsStore()
    #endif
    public let realtime = MockRealtime()

    public init() {}

    /// Builds an `APIEnvironment` wired to this mock (in-memory credentials, mock realtime).
    public func environment(appVersion: String = "0.1", build: String = "1") -> APIEnvironment {
        let realtime = self.realtime
        var environment = APIEnvironment(
            baseURL: URL(string: "https://mock.interlinedlist.invalid")!,
            transport: self,
            credentials: InMemoryCredentialStore(),
            realtime: { _, _ in realtime },
            appVersion: appVersion,
            build: build,
            isMock: true
        )
        environment.uploader = MediaUploader { [weak self] url, _, _, _, _ in self?.completeUpload(url) }
        return environment
    }

    // MARK: - Test hooks

    /// Expires every access token, so the next request exercises the refresh path.
    public func expireAccessTokens() {
        state.lock.withLock { state.tokens.removeAll() }
    }

    /// Simulates another person posting, and the matching realtime hint.
    public func simulatePost(byHandle handle: String, _ content: String) {
        let id: String? = state.lock.withLock {
            guard let author = state.user(handleOrID: handle) else { return nil }
            return state.post(by: author.id, content)
        }
        if id != nil { realtime.emit(channel: "feed", type: "timeline.new", data: ["id": .optional(id)]) }
    }

    /// Simulates a notification arriving for the signed-in user.
    public func simulateFollow(of handle: String, byHandle follower: String) {
        state.lock.withLock {
            guard let target = state.user(handleOrID: handle), let actor = state.user(handleOrID: follower) else { return }
            state.follows.insert("\(actor.id)>\(target.id)")
            state.notify(target.id, category: "social.follow", actor: actor.id,
                         title: "\(actor.displayName) followed you", route: "/@\(actor.handle)")
        }
        realtime.emit(channel: "user", type: "notification.created")
        realtime.emit(channel: "user", type: "notification.unread_count")
    }

    // MARK: - ClientTransport

    public func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var data = Data()
        if let body { data = try await Data(collecting: body, upTo: 32 * 1_048_576) }
        let json = data.isEmpty ? nil : try? JSONDecoder().decode(JSONValue.self, from: data)
        let path = request.path ?? "/"
        let components = URLComponents(string: path)
        let query = Dictionary(
            (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { _, last in last }
        )
        let segments = (components?.path ?? path).split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        let bearer = request.headerFields[.authorization]?.replacingOccurrences(of: "Bearer ", with: "")
        let headers = Dictionary(request.headerFields.map { ($0.name.canonicalName.lowercased(), $0.value) },
                                 uniquingKeysWith: { _, last in last })
        var call = MockCall(operationID: operationID, method: request.method, segments: segments,
                            query: query, body: json, bearer: bearer, headers: headers)
        call.rawBody = data
        let reply = state.lock.withLock { handle(call) }
        for event in reply.events { realtime.emit(channel: event.channel, type: event.type, data: event.data) }

        var response = HTTPResponse(status: .init(code: reply.status))
        for (name, value) in reply.headers {
            if let field = HTTPField.Name(name) { response.headerFields[field] = value }
        }
        if let binary = reply.binary {
            response.headerFields[.contentType] = "application/octet-stream"
            return (response, HTTPBody(binary))
        }
        if let text = reply.text {
            response.headerFields[.contentType] = reply.contentType
            return (response, HTTPBody(Data(text.utf8)))
        }
        guard let payload = reply.body else { return (response, nil) }
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(payload.jsonString().utf8)))
    }
}

struct MockCall {
    var operationID: String
    var method: HTTPRequest.Method
    var segments: [String]
    var query: [String: String]
    var body: JSONValue?
    var bearer: String?
    /// Request headers, lower-cased names.
    var headers: [String: String] = [:]
    /// The request body as sent (binary bodies such as Yjs updates).
    var rawBody = Data()

    /// The path segment after `name` (for example the id after `messages`).
    func segment(after name: String) -> String? {
        guard let index = segments.firstIndex(of: name), index + 1 < segments.count else { return nil }
        return segments[index + 1]
    }

    func string(_ key: String) -> String? { body?[key]?.stringValue }
    func int(_ key: String) -> Int? { query[key].flatMap(Int.init) }
}

struct MockReply {
    var status: Int
    var body: JSONValue?
    var events: [(channel: String, type: String, data: JSONValue)] = []
    var headers: [String: String] = [:]
    /// A non-JSON body (for example a Markdown export) with its content type.
    var text: String?
    var contentType = "application/json"
    /// A binary body (`application/octet-stream`), for example `GET /documents/{id}/state`.
    var binary: Data?

    static func ok(_ body: JSONValue) -> MockReply { MockReply(status: 200, body: body) }
    static func created(_ body: JSONValue) -> MockReply { MockReply(status: 201, body: body) }
    static let noContent = MockReply(status: 204, body: nil)

    static func error(_ status: Int, _ code: String, _ message: String) -> MockReply {
        MockReply(status: status, body: ["error": ["code": .string(code), "message": .string(message)]])
    }

    static let unauthenticated = error(401, "unauthenticated", "Sign in again.")
    static let notFound = error(404, "not_found", "That doesn't exist or you can't see it.")

    func with(event type: String, on channel: String = "user", data: JSONValue = [:]) -> MockReply {
        var copy = self
        copy.events.append((channel, type, data))
        return copy
    }
}
